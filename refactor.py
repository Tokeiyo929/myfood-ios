import io, sys
sys.stdout.reconfigure(encoding='utf-8')
W = 'D:/GitHub/MyFood/myfood-worker/src/worker.js'
w = io.open(W, encoding='utf-8', newline='').read()

# --- 1. Replace scheduled handler with shared function + thin handler ---
start = w.find('  async scheduled(controller, env, ctx) {')
end = w.find('  async fetch(request, env) {', start)
assert start > 0 and end > start

new_block = """  async scheduled(controller, env, ctx) {
    const r = await runCosCleanup(env);
    console.log('[cos-orphan-clean] cos=' + r.cos + ' db=' + r.db + ' orphan=' + r.orphan + ' deleted=' + r.deleted.length);
  },
"""
shared_fn = """async function runCosCleanup(env) {
  const sql = neon(env.DATABASE_URL);
  await ensureSchema(sql);
  const stats = await sql`SELECT image_path FROM foods WHERE image_path <> ''`;
  const referenced = new Set(stats.map(r => r.image_path));
  const keys = [];
  let marker = "";
  for (let i = 0; i < 100; i++) {
    const q = await cosListQuery(env, marker);
    const url = new URL(`https://${cosConfig(env).host}/?${q}`);
    const res = await fetch(url.toString(), { headers: { "User-Agent": "myfood-worker" } });
    if (!res.ok) throw new Error("COS list " + res.status);
    const text = await res.text();
    const keyRe = /<Key>([^<]+)<\\/Key>/g;
    let m, last = null;
    while ((m = keyRe.exec(text))) { keys.push(m[1]); last = m[1]; }
    const trunc = /<IsTruncated>true<\\/IsTruncated>/.test(text);
    if (!trunc || !last) break;
    marker = last;
  }
  const orphans = keys.filter(k => !referenced.has(k));
  const deleted = [];
  for (const key of orphans) {
    const ok = await cosDeleteObject(env, key);
    if (ok) deleted.push(key);
  }
  await sql`CREATE TABLE IF NOT EXISTS cleanup_log (id SERIAL PRIMARY KEY, ran_at TIMESTAMPTZ DEFAULT now(), cos_count INT, db_count INT, orphan_count INT, deleted_keys TEXT[])`;
  await sql`INSERT INTO cleanup_log (cos_count, db_count, orphan_count, deleted_keys) VALUES (${keys.length}, ${referenced.size}, ${orphans.length}, ${deleted})`;
  return { cos: keys.length, db: referenced.size, orphan: orphans.length, deleted };
}
"""
# remove GITHUB_TOKEN issue post from old body: it's inside replaced region, gone.

w = w[:start] + new_block + w[end:]

# insert shared fn before cosDeleteObject
anchor = 'async function cosDeleteObject(env, key) {'
assert w.count(anchor) == 1
w = w.replace(anchor, shared_fn + '\n' + anchor)

# --- 2. Add /api/cos-clean endpoint ---
anchor2 = '      if (path === "/api/migrate-regions") {'
assert w.count(anchor2) == 1
endpoint = """      if (path === "/api/cos-clean" && request.method === "POST") {
        if (request.headers.get("x-cleanup-token") !== env.CLEANUP_TOKEN) return json({ error: "unauthorized" }, 401);
        const r = await runCosCleanup(env);
        return json(r);
      }
"""
w = w.replace(anchor2, endpoint + anchor2)

io.open(W, 'w', encoding='utf-8', newline='').write(w)
print('refactor done')
