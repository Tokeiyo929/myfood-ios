import io,sys
sys.stdout.reconfigure(encoding="utf-8")
W=r"D:/GitHub/MyFood/myfood-worker/src/worker.js"
c=io.open(W,encoding="utf-8",newline="").read()
old='    } catch (e) {\n      console.error(e);\n      return json({ error: "internal server error" }, 500);'
# detect actual newline
import re
m=re.search(r'\} catch \(e\) \{(\r?\n)\s*console\.error\(e\);(\r?\n)\s*return json\(\{ error: "internal server error" \}, 500\);', c)
print("regex match:", bool(m))
if m:
    nl=m.group(1)
    seg=c[m.start():m.end()]
    newseg='} catch (e) {'+nl+'      console.error("[api-error]", e && e.message, e && e.stack);'+nl+'      return json({ error: "internal server error", detail: String(e && e.message) }, 500);'
    c=c[:m.start()]+newseg+c[m.end():]
    io.open(W,"w",encoding="utf-8",newline="").write(c)
    print("written")
