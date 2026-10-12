import io
src = io.open(r'D:\GitHub\MyFood\myfood-worker\src\worker.js', encoding='utf-8').read()
names = ["parseMeta", "parseHeicExif", "parseJpegExif", "parseTiff", "calcGps"]
result = []
for name in names:
    i = src.find("function " + name)
    if i == -1:
        print("MISS", name); continue
    j = src.find("{", i)
    d = 0; k = j
    while k < len(src):
        if src[k] == "{": d += 1
        elif src[k] == "}":
            d -= 1
            if d == 0: break
        k += 1
    result.append(src[i:k+1])
body = "const fs = require(\"fs\");\n" + "\n\n".join(result) + "\nconst b = fs.readFileSync(\"C:\\\\Users\\\\tuqingyu\\\\Desktop\\\\tempphoto\\\\IMG_1119.HEIC\");\nconst ab = b.buffer.slice(b.byteOffset, b.byteOffset + b.byteLength);\nconsole.log(\"LEN\", ab.byteLength);\nconsole.log(\"RESULT=\n\n" + "JSON.stringify(parseMeta(ab)));\n"
io.open(r'D:\GitHub\MyFood\myfood-worker\testheic_ok.js', 'w', encoding='utf-8').write(body)
print("written")
