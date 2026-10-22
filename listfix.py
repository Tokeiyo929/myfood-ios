import io,sys
sys.stdout.reconfigure(encoding="utf-8")
W=r"D:/GitHub/MyFood/myfood-worker/src/worker.js"
c=io.open(W,encoding="utf-8",newline="").read()
old='          if (["categories", "ingredients", "flavors"].some(key => !Array.isArray(f[key])) || (f.comment != null && !Array.isArray(f.comment))) return json({ error: "invalid list field" }, 400);'
new='          if (["categories", "ingredients", "flavors", "comment"].some(key => f[key] != null && !Array.isArray(f[key]))) return json({ error: "invalid list field" }, 400);'
n=c.count(old)
print("found:",n)
if n==1:
    c=c.replace(old,new)
    io.open(W,"w",encoding="utf-8",newline="").write(c)
    print("written")
