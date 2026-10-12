import io
p = r'D:\GitHub\MyFood\myfood-worker\src\worker.js'
with io.open(p, encoding='utf-8') as f:
    c = f.read()
old = "      const s = base + dv.getUint32(en + 8, little);\n      const rat = function (idx) { const p = s + idx * 8; const num = dv.getUint32(p, little); const den = dv.getUint32(p + 4, little); return den ? num / den : 0; };\n      if (tag === 1) { latRef = String.fromCharCode(dv.getUint8(s)); }\n      else if (tag === 3) { lngRef = String.fromCharCode(dv.getUint8(s)); }\n      else if (tag === 2) { lat = rat(0) + rat(1) / 60 + rat(2) / 3600; }\n      else if (tag === 4) { lng = rat(0) + rat(1) / 60 + rat(2) / 3600; }"
new = "      const cnt = dv.getUint32(en + 4, little);\n      const type = dv.getUint16(en + 2, little);\n      const s = (type === 2) ? (en + 8) : (base + dv.getUint32(en + 8, little));\n      const rat = function (idx) { const p = s + idx * 8; const num = dv.getUint32(p, little); const den = dv.getUint32(p + 4, little); return den ? num / den : 0; };\n      if (tag === 1) { latRef = String.fromCharCode(dv.getUint8(s)); }\n      else if (tag === 3) { lngRef = String.fromCharCode(dv.getUint8(s)); }\n      else if (tag === 2) { lat = rat(0) + rat(1) / 60 + rat(2) / 3600; }\n      else if (tag === 4) { lng = rat(0) + rat(1) / 60 + rat(2) / 3600; }"
if old in c:
    c = c.replace(old, new)
    with io.open(p, 'w', encoding='utf-8') as f:
        f.write(c)
    print("calcGps type2 inline fixed")
else:
    print("notfound")
