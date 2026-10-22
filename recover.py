import io,sys
sys.stdout.reconfigure(encoding="utf-8")
P=r"D:/GitHub/MyFood/myfood-worker/src/worker.js"
c=io.open(P,encoding="utf-8",newline="").read()
# File got mangled: PATCH-section replacement landed INSIDE a duplicated fragment.
# Safest recovery: rebuild worker.js = current version from git HEAD (a8c516e) + reapply the 4 fixes:
#   1. preference optional guard (already in a8c516e)
#   2. list fields optional (already in a8c516e)
#   3. price optional: 'f.price === "" ?' -> add undefined check
#   4. sets->queryText rewrite for image PATCH (the colVals approach)
# plus errlog detail. Get git version:
import subprocess
p=subprocess.run(["git","-C",r"D:/GitHub/MyFood/myfood-worker","show","HEAD:src/worker.js"],capture_output=True,encoding="utf-8",errors="replace")
good=p.stdout
print("git version len:", len(good), "lines:", good.count("\n"))
print("has pref guard:", "f.preference != null" in good)
print("has list fix:", '"flavors", "comment"].some(key => f[key] != null' in good)
open("/tmp/worker_head.txt","w",encoding="utf-8").write("saved")
# stash the good version to a temp file on Windows for scripted patching
import io
io.open(r"D:/GitHub/MyFood/myfood-worker/worker_good.js","w",encoding="utf-8",newline="").write(good)
