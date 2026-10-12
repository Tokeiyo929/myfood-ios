const fs = require("fs");
const b = fs.readFileSync("C:\\Users\\tuqingyu\\Desktop\\tempphoto\\IMG_1119.HEIC");
const ab = b.buffer.slice(b.byteOffset, b.byteOffset + b.byteLength);
const a = new Uint8Array(ab);
const dv = new DataView(ab);
let off = 0, metaOff = -1;
while (off + 8 <= ab.byteLength) { const size = dv.getUint32(off); const type = String.fromCharCode(a[off+4],a[off+5],a[off+6],a[off+7]); console.log("box", type, "at", off, "size", size); if (type === "meta") { metaOff = off; break; } if (size < 8 || off + size > ab.byteLength) break; off += size; }
if (metaOff === -1) { console.log("noMeta", JSON.stringify(String.fromCharCode(a[8],a[9],a[10],a[11]))); process.exit(); }
const metaEnd = metaOff + dv.getUint32(metaOff);
let p = metaOff + 12;
while (p + 8 <= metaEnd) { const size = dv.getUint32(p); const type = String.fromCharCode(a[p+4],a[p+5],a[p+6],a[p+7]); console.log("  sub", type, "at", p, "size", size); if (type === "iinf") { const iin = p + 8; const entryCount = dv.getUint16(iin); let q = iin + 2; for (let k = 0; k < entryCount; k++) { const isz = dv.getUint32(q); const it = String.fromCharCode(a[q+4],a[q+5],a[q+6],a[q+7]); const itemId = dv.getUint16(q+12); const tt = String.fromCharCode(a[q+16],a[q+17],a[q+18],a[q+19]); console.log("    infe item", itemId, "type", tt); q += (isz || 12); } }
  if (type === "iloc") { const ver = a[p+4]; const il = p + 8; const offsetLen = a[il]; const baseOffLen = a[il+2]; console.log("    iloc ver", ver, "offsetLen", offsetLen, "baseOffLen", baseOffLen); const itemCount = (ver<2)?dv.getUint16(il+3):dv.getUint32(il+4); console.log("    itemCount", itemCount); let q = il + 3 + (ver<2?2:4); const osz = (offsetLen>>4); const lsz = (offsetLen&0x0F); for (let k = 0; k < itemCount; k++) { const id = (ver<2)?dv.getUint16(q):dv.getUint32(q); q += (ver<2?2:4); const dc = dv.getUint16(q); q += 2; let boff = 0; if (ver>=2) { boff = dv.getUint32(q); q += 4; } for (let c = 0; c < dc; c++) { let eo = 0; for (let x=0;x<osz;x++) eo = eo*256 + a[q+x]; q += (osz||4); let ln = 0; for (let x=0;x<(lsz||0);x++) ln = ln*256 + a[q+x]; q += (lsz||4); console.log("      item", id, "extoff", eo, "len", ln); } } }
  const next = p + size; if (next <= p) break; p = next;
}
