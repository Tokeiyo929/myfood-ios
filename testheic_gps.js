const fs = require("fs");
const b = fs.readFileSync("C:\\Users\\tuqingyu\\Desktop\\tempphoto\\IMG_1119.HEIC"); const ab = b.buffer.slice(b.byteOffset, b.byteOffset + b.byteLength);
const a = new Uint8Array(ab); const dv = new DataView(ab);
const base = 18530; const little = dv.getUint16(base)===0x4949; console.log("little", little);
const ifd0 = dv.getUint32(base+4, little); let ptr=base+ifd0; const count=dv.getUint16(ptr,little); console.log("count",count);
let gpsPtr=null;
for(let i=0;i<count;i++){ const en=ptr+2+i*12; console.log(" ifd0 tag", dv.getUint16(en,little), "type", dv.getUint16(en+2,little)); if(dv.getUint16(en,little)===0x8825) gpsPtr=dv.getUint32(en+8,little); }
console.log("gpsPtr", gpsPtr);
if(gpsPtr!=null){ const gp=base+gpsPtr; const gc=dv.getUint16(gp,little); console.log("gps count",gc); for(let i=0;i<gc;i++){ const en=gp+2+i*12; console.log("  gps tag",dv.getUint16(en,little),"type",dv.getUint16(en+2,little),"cnt",dv.getUint32(en+4,little),"off",dv.getUint32(en+8,little)); } }
