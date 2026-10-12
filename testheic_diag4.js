const fs = require("fs");
const b = fs.readFileSync("C:\\Users\\tuqingyu\\Desktop\\tempphoto\\IMG_1119.HEIC"); const ab = b.buffer.slice(b.byteOffset, b.byteOffset + b.byteLength);
const a = new Uint8Array(ab); const dv = new DataView(ab);
let off = 0, metaOff = -1;
while (off + 8 <= ab.byteLength) { const size = dv.getUint32(off); const type = String.fromCharCode(a[off+4],a[off+5],a[off+6],a[off+7]); if (type === "meta") { metaOff = off; break; } if (size < 8 || off + size > ab.byteLength) break; off += size; }
const metaEnd = metaOff + dv.getUint32(metaOff);
let p = metaOff + 12;
while (p + 8 <= metaEnd) { const size = dv.getUint32(p); const type = String.fromCharCode(a[p+4],a[p+5],a[p+6],a[p+7]); if (type === "iinf") { const iin = p + 8; const entryCount = dv.getUint16(iin); let q = iin + 2; for (let k = 0; k < entryCount; k++) { const isz = dv.getUint32(q); const it = String.fromCharCode(a[q+4],a[q+5],a[q+6],a[q+7]); if (it === "infe") { const inf = q + 8; const ver = a[inf]; const id = dv.getUint16(inf+4); const tt = String.fromCharCode(a[inf+8],a[inf+9],a[inf+10],a[inf+11]); if (tt==="Exif") console.log("EXIF item id", id, "ver", ver); } q += (isz || 12); } }
  if (type === "iloc") { const fo = p + 8; const ver = a[fo]; const olen = a[fo+4], llen = a[fo+5], blen = a[fo+6]; const itemCount = (ver<2)?dv.getUint16(fo+7):dv.getUint32(fo+8); console.log("iloc ver", ver, "olen", olen, "llen", llen, "blen", blen, "count", itemCount); let q = fo + (ver<2?9:12); const osz = olen>>4, lsz = olen&15;
    function rd(at,n){let v=0;for(let x=0;x<n;x++)v=v*256+a[at+x];return v;}
    for (let k=0;k<itemCount;k++){ const id=(ver<2)?dv.getUint16(q):dv.getUint32(q); q+=(ver<2?2:4); if(ver>=2)q+=2; const dc=dv.getUint16(q); q+=2; for(let c=0;c<dc;c++){ const base=rd(q,blen); q+=blen; const eo=rd(q,osz||4); q+=(osz||4); const ln=rd(q,lsz||4); q+=(lsz||4); console.log("  item",id,"base",base,"eo",eo,"len",ln); } } }
  const next = p + size; if (next <= p) break; p = next;
}
