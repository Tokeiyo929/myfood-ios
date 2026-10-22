import io,sys
sys.stdout.reconfigure(encoding="utf-8")
W=r"D:/GitHub/MyFood/myfood-worker/src/worker.js"
c=io.open(W,encoding="utf-8",newline="").read()
i=c.find('return json({ error: "internal server error" }')
print(repr(c[max(0,i-200):i+60]))
