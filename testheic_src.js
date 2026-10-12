const fs = require("fs");
const b = fs.readFileSync("C:\\Users\\tuqingyu\\Desktop\\tempphoto\\IMG_1119.HEIC");
const a = new Uint8Array(b);
// 搜 "Exif\x00\x00" 后找 TIFF
for (let i = 0; i < a.length - 8; i++) {
  if (a[i]===0x45 && a[i+1]===0x78 && a[i+2]===0x69 && a[i+3]===0x66 && a[i+4]===0x00 && a[i+5]===0x00) {
    const t = a[i+6];
    const isII = (a[i+6]===0x49&&a[i+7]===0x49) || (a[i+6]===0x4d&&a[i+7]===0x4d);
    if (isII) { console.log("Exif TIFF at", i); break; }
    console.log("Exif\x00\x00 at", i, "next", a[i+6], a[i+7]);
  }
}
console.log("total", a.length);
