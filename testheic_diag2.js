const fs = require("fs");
const b = fs.readFileSync("C:\\Users\\tuqingyu\\Desktop\\tempphoto\\IMG_1119.HEIC");
const ab = b.buffer.slice(b.byteOffset, b.byteOffset + b.byteLength);
const dv = new DataView(ab);
let off = 0, metaOff = -1;
while (off + 8 <= ab.byteLength) { const size = dv.getUint32(off); const type = String.fromCharCode(ab[off+4],ab[off+5],ab[off+6],ab[off+7]); console.log("box", type, "at", off, "size", size); if (type === "meta") { metaOff = off; break; } if (size < 8 || off + size > ab.byteLength) break; off += size; }
if (metaOff === -1) { console.log("noMeta"); process.exit(); }
const metaEnd = metaOff + dv.getUint32(metaOff);
let p = metaOff + 8;
while (p + 8 <= metaEnd) { const size = dv.getUint32(p); const type = String.fromCharCode(ab[p+4],ab[p+5],ab[p+6],ab[p+7]); console.log("  sub", type, "at", p, "size", size); if (type === "iinf") { const iin = p + 8; const entryCount = dv.getUint16(iin); let q = iin + 2; for (let k = 0; k < entryCount; k++) { const isz = dv.getUint32(q); const it = String.fromCharCode(ab[q+4],ab[q+5],ab[q+6],ab[q+7]); const itemId = dv.getUint16(q+12); const tt = String.fromCharCode(ab[q+16],ab[q+17],ab[q+18],ab[q+19]); console.log("    infe item", itemId, "type", tt); q += (isz || 12); } }
  if (type === "iloc") { const ver = ab[p+4]; const il = p + 8; const offsetLen = ab[il]; const baseOffLen = ab[il+2]; console.log("    iloc ver", ver, "offsetLen", offsetLen, "baseOffLen", baseOffLen); const itemCount = (ver<2)?dv.getUint16(il+3):dv.getUint32(il+4); console.log("    itemCount", itemCount); let q = il + 3 + (ver<2?2:4); const offSize = (offsetLen>>4)+ (offsetLen&0x0F ? 0 : 0); const osz = (offsetLen>>4); const lsz = (offsetLen&0x0F); console.log("    offSz", osz, "lenSz", lsz); for (let k = 0; k < itemCount; k++) { const id = (ver<2)?dv.getUint16(q):dv.getUint32(q); q += (ver<2?2:4); const dc = dv.getUint16(q); q += 2; let boff = 0; if (ver>=2) { const bs = dv.getUint32(q); q += 4; boff = bs; } for (let c = 0; c < dc; c++) { const eo = dv.getUint32(q); q += (osz||4); const ln = dv.getUint32(q); q += (lsz||4); console.log("      item", id, "extoff", eo, "len", ln, "base", boff); } } }
  const next = p + size; if (next <= p) break; p = next;
}

