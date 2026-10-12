const fs = require("fs");
// 只测 HEIC iloc/exif 解析 (打印诊断)
const b = fs.readFileSync("C:\\Users\\tuqingyu\\Desktop\\tempphoto\\IMG_1119.HEIC");
const ab = b.buffer.slice(b.byteOffset, b.byteOffset + b.byteLength);
const dv = new DataView(ab);
let off = 0, metaOff = -1;
while (off + 8 <= ab.byteLength) { const size = dv.getUint32(off); const type = String.fromCharCode(ab[off+4],ab[off+5],ab[off+6],ab[off+7]); console.log("box", type, "at", off, "size", size); if (type === "meta") { metaOff = off; break; } if (size < 8 || off + size > ab.byteLength) break; off += size; }
if (metaOff === -1) { console.log("noMeta"); process.exit(); }
const metaSize = dv.getUint32(metaOff); const metaEnd = metaOff + metaSize;
let p = metaOff + 8;
while (p + 8 <= metaEnd) { const size = dv.getUint32(p); const type = String.fromCharCode(ab[p+4],ab[p+5],ab[p+6],ab[p+7]); console.log("  meta subbox", type, "at", p, "size", size); if (type === "iinf") { const iin = p + 8; const entryCount = dv.getUint16(iin); let q = iin + 2; for (let k = 0; k < entryCount; k++) { const isz = dv.getUint32(q); const it = String.fromCharCode(ab[q+4],ab[q+5],ab[q+6],ab[q+7]); const ver = ab[q+8]; const itemId = dv.getUint16(q+12); const itemTypePos = q+16; const tt = String.fromCharCode(ab[itemTypePos],ab[itemTypePos+1],ab[itemTypePos+2],ab[itemTypePos+3]); console.log("    infe item", itemId, "type", tt, "ver", ver); q += (isz || 12); } }
  if (type === "iloc") { const ver = ab[p+4]; const il = p + 8; const offsetLen = ab[il]; const lengthLen = ab[il+1]; const baseOffLen = ab[il+2]; console.log("    iloc ver", ver, "offsetLen", offsetLen, "lengthLen", lengthLen, "baseOffLen", baseOffLen); const itemCount = (ver<2)?dv.getUint16(il+3):dv.getUint32(il+4); console.log("    itemCount", itemCount); let q = il + 3 + (ver<2?2:4); let baseOff = 0; if (ver >= 2) { /* base offset after itemCount */ }
    for (let k = 0; k < itemCount; k++) { const id = (ver<2)?dv.getUint16(q):dv.getUint32(q); q += (ver<2?2:4); console.log("    item", id); const dc = d(at=q); function d(at){const v=dv.getUint16(at); return v;} q+=2; for (let c = 0; c < dc; c++) { const eo = dv.getUint32(q); q += 4; const ln = dv.getUint32(q); q += 4; console.log("      extent off", eo, "len", ln); } } }
  const next = p + size; if (next <= p) break; p = next;
}
