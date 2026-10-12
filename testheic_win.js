const fs = require("fs");
const src = fs.readFileSync("D:\\GitHub\\MyFood\\myfood-worker\\src\\worker.js", "utf8");
function extract(name) {
  const i = src.indexOf("function " + name);
  if (i === -1) return "";
  let d = 0, j = src.indexOf("{", i);
  for (let k = j; k < src.length; k++) { if (src[k] === "{") d++; else if (src[k] === "}") { d--; if (d === 0) return src.slice(i, k + 1); } }
  return src.slice(i, j + 1);
}
const code = ["parseMeta","parseHeicExif","parseTiff","parseJpegExif","calcGps"].map(extract).join("\n");
eval(code);
const b = fs.readFileSync("C:\\Users\\tuqingyu\\Desktop\\tempphoto\\IMG_1119.HEIC");
const ab = b.buffer.slice(b.byteOffset, b.byteOffset + b.byteLength);
console.log("RESULT=" + JSON.stringify(parseMeta(ab)));
