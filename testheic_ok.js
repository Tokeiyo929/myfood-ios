const fs = require('fs');
function parseMeta(buf) {
  try {
    const b = new Uint8Array(buf);
    if (buf.byteLength >= 8) {
      const t = String.fromCharCode(b[4], b[5], b[6], b[7]);
      const brand = String.fromCharCode(b[8], b[9], b[10], b[11]);
      if (brand === "heic" || brand === "heix" || brand === "hevc" || brand === "mif1" || brand === "avif") return parseHeicExif(buf);
    }
    return parseJpegExif(buf);
  } catch (e) { return {}; }
}
function parseHeicExif(buf) {
  try {
    const dv = new DataView(buf);
    let off = 0;
    let metaOff = -1;
    while (off + 8 <= buf.byteLength) {
      const size = dv.getUint32(off);
      const type = String.fromCharCode(dv.getUint8(off+4), dv.getUint8(off+5), dv.getUint8(off+6), dv.getUint8(off+7));
      if (type === "meta") { metaOff = off; break; }
      if (size < 8 || off + size > buf.byteLength) break;
      off += size;
    }
    if (metaOff === -1) return {};
    const metaStart = metaOff + 4;
    const metaSize = dv.getUint32(metaOff) || (buf.byteLength - metaOff);
    const metaEnd = metaOff + metaSize;
    let exifId = null; let iloc = null; let exifOff = null; let exifLen = null;
    let p = metaStart + 4; // meta fullbox(version+flags)
    while (p + 8 <= metaEnd) {
      const size = dv.getUint32(p);
      const type = String.fromCharCode(dv.getUint8(p+4), dv.getUint8(p+5), dv.getUint8(p+6), dv.getUint8(p+7));
      if (size === 1) { const sz = Number(dv.getUint32(p+8)) || (p+16); p = p + sz; continue; }
      if (size < 8) break;
      if (type === "iinf") {
        const iin = p + 8;
        const entryCount = dv.getUint16(iin);
        let q = iin + 2;
        for (let k = 0; k < entryCount && q + 8 <= metaEnd; k++) {
          const isz = dv.getUint32(q); const itype = String.fromCharCode(dv.getUint8(q+4), dv.getUint8(q+5), dv.getUint8(q+6), dv.getUint8(q+7));
          if (itype === "infe" && !exifId) {
            const idOff = q + 8 + 4; // version+flags already? infe: fullbox(4)+item_ID(2)+protection(2)+item_type(4) -> item_type at q+? }
            const itemTypePos = q + 8 + 4 + 4;
            const it = String.fromCharCode(dv.getUint8(itemTypePos), dv.getUint8(itemTypePos+1), dv.getUint8(itemTypePos+2), dv.getUint8(itemTypePos+3));
            if (it === "Exif") { exifId = dv.getUint16(q + 8 + 4); }
          }
          q += (isz || 12);
        }
      } else if (type === "iloc") {
        const ver = dv.getUint8(p+4);
        const il = p + 8;
        const sizeLen = (ver < 2) ? 4 : 4, baseOffLen = (ver < 2) ? 4 : 8, idxLen = (ver < 2) ? 2 : 4;
        const offsetLen = dv.getUint8(il); const so = (offsetLen >> 4) + 4;
        const itemCount = (ver < 2) ? dv.getUint16(il+1) : dv.getUint32(il + 4);
        let q = il + 1 + (ver < 2 ? 2 : 4);
        for (let k = 0; k < itemCount; k++) {
          const id = (ver < 2) ? dv.getUint16(q) : dv.getUint32(q);
          q += (ver < 2 ? 2 : 4);
          const dc = dv.getUint16(q); q += 2;
          q += 1; // reserved
          for (let c = 0; c < dc; c++) {
            const eo = (so === 4) ? dv.getUint32(q) : 0; q += (so === 4 ? 0 : so);
            q += 4;
            if (id === exifId) { exifOff = eo; exifLen = dv.getUint32(q - 4); }
          }
        }
        iloc = true;
      }
      const next = p + size;
      if (next <= p) break;
      p = next;
    }
    if (exifOff == null) return {};
    const dataOff = exifOff;
    if (dataOff + 4 > buf.byteLength) return {};
    return parseTiff(dv, dataOff);
  }
function parseJpegExif(buf) {
  try {
    const dv = new DataView(buf);
    let off = 0; const attr = new Uint8Array(buf);
    if (attr[0] !== 0xFF || attr[1] !== 0xD8) return {};
    off = 2;
    while (off + 4 < buf.byteLength) {
      if (attr[off] !== 0xFF) { off++; continue; }
      const marker = attr[off + 1];
      if (marker === 0xDA || marker === 0xD9) break;
      const len = dv.getUint16(off + 2);
      if (marker === 0xE1) {
        if (attr[off + 4] === 0x45 && attr[off + 5] === 0x78 && attr[off + 6] === 0x69 && attr[off + 7] === 0x66) {
          return parseTiff(dv, off + 10, buf.byteLength);
        }
      }
      off += 2 + len;
    }
  } catch (e) {}
  return {};
}
function parseTiff(dv, base, end) {
  try {
    const little = dv.getUint16(base) === 0x4949;
    const ifd0 = dv.getUint32(base + 4, little);
    let ptr = base + ifd0;
    let exifPtr = null, gpsPtr = null;
    const count = dv.getUint16(ptr, little);
    for (let i = 0; i < count; i++) {
      const entry = ptr + 2 + i * 12;
      const tag = dv.getUint16(entry, little);
      const type = dv.getUint16(entry + 2, little);
      if (tag === 0x8769) exifPtr = dv.getUint32(entry + 8, little);
      if (tag === 0x8825) gpsPtr = dv.getUint32(entry + 8, little);
      if (tag === 0x9003 && type === 2) {
        const cnt = dv.getUint32(entry + 4, little);
        const strOff = dv.getUint32(entry + 8, little);
        const s = base + strOff;
        let str = "";
        for (let k = 0; k < cnt - 1; k++) str += String.fromCharCode(dv.getUint8(s + k));
        return { taken_at: str, gps: calcGps(dv, base, gpsPtr, little) };
      }
    }
    if (exifPtr) {
      const exp = base + exifPtr;
      const ec = dv.getUint16(exp, little);
      for (let i = 0; i < ec; i++) {
        const e = exp + 2 + i * 12;
        const tag = dv.getUint16(e, little);
        const type = dv.getUint16(e + 2, little);
        if (tag === 0x9003 && type === 2) {
          const cnt = dv.getUint32(e + 4, little);
          const strOff = dv.getUint32(e + 8, little);
          const s = base + strOff;
          let str = "";
          for (let k = 0; k < cnt - 1; k++) str += String.fromCharCode(dv.getUint8(s + k));
          return { taken_at: str, gps: calcGps(dv, base, gpsPtr, little) };
        }
      }
    }
  } catch (e) {}
  return {};
}
function calcGps(dv, base, gpsPtr, little) {
  try {
    const gp = base + gpsPtr;
    const gc = Math.min(dv.getUint16(gp, little), 32);
    let lat = null, lng = null, latRef = null, lngRef = null;
    for (let i = 0; i < gc; i++) {
      const en = gp + 2 + i * 12;
      const tag = dv.getUint16(en, little);
      const s = base + dv.getUint32(en + 8, little);
      const rat = function (idx) { const p = s + idx * 8; const num = dv.getUint32(p, little); const den = dv.getUint32(p + 4, little); return den ? num / den : 0; };
      if (tag === 1) { latRef = String.fromCharCode(dv.getUint8(s)); }
      else if (tag === 3) { lngRef = String.fromCharCode(dv.getUint8(s)); }
      else if (tag === 2) { lat = rat(0) + rat(1) / 60 + rat(2) / 3600; }
      else if (tag === 4) { lng = rat(0) + rat(1) / 60 + rat(2) / 3600; }
    }
    if (lat == null || lng == null) return null;
    if (latRef === "S") lat = -lat;
    if (lngRef === "W") lng = -lng;
    return { latitude: lat, longitude: lng };
  } catch (e) { return null; }
}
const b = fs.readFileSync("C:\\Users\\tuqingyu\\Desktop\\tempphoto\\IMG_1119.HEIC");
const ab = b.buffer.slice(b.byteOffset, b.byteOffset + b.byteLength);
console.log("LEN", ab.byteLength);
console.log("RESULT=" + JSON.stringify(parseMeta(ab)));