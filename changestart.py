import io
w = r"D:/GitHub/MyFood/myfood-worker/src/worker.js"
c = io.open(w, encoding="utf-8").read()
c = c.replace("MIN(created_at) AS start_date", "'2026-09-29' AS start_date")
io.open(w, "w", encoding="utf-8").write(c)
print("start fixed:", "'2026-09-29' AS start_date" in c)
