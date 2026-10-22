import io,sys
sys.stdout.reconfigure(encoding="utf-8")
W=r"D:/GitHub/MyFood/myfood-worker/src/worker.js"
c=io.open(W,encoding="utf-8",newline="").read()
# show the PATCH fields validation line as currently on disk
i=c.find("invalid fields")
print(repr(c[max(0,i-260):i+60]))
# check git status: is the fix committed? "nothing to commit" earlier suggests a previous run committed it.
