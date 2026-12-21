// 直连 Neon 分段写入 europe-desserts.js（本机 workers.dev 被墙时用这个；
// 网络可达时用 seed-categories.js 走 API）。
// 用法（URL 从环境变量传，不落盘）：
//   NEON_URL="postgres://..." node scripts/seed-categories-db.js --countries 意大利,法国
//   NEON_URL="postgres://..." node scripts/seed-categories-db.js --dry
const { neon } = require('@neondatabase/serverless');
const DESSERTS = require('./europe-desserts');

const args = process.argv.slice(2);
const dry = args.includes('--dry');
const countriesArg = args.includes('--countries') ? args[args.indexOf('--countries') + 1] : '';
const countries = countriesArg ? countriesArg.split(',').map(s => s.trim()).filter(Boolean) : null;

const groups = {};
DESSERTS.forEach(d => { (groups[d.parentcategories] = groups[d.parentcategories] || []).push(d); });

// 本机到 Neon 的链路不稳（ECONNRESET 频发），单条最多重试 3 次；upsert 幂等，重试安全
async function withRetry(fn, what) {
  for (let i = 1; ; i += 1) {
    try {
      return await fn();
    } catch (e) {
      if (i >= 3) throw e;
      console.log(`[seed-db] retry ${i} (${what}): ${e.message}`);
      await new Promise(r => setTimeout(r, 2000));
    }
  }
}

async function main() {
  const sql = neon(process.env.NEON_URL);
  const existing = await withRetry(() => sql`SELECT name, parentcategories FROM categories`, 'select');
  const byName = {};
  existing.forEach(it => { byName[it.name] = it.parentcategories; });

  let total = 0;
  for (const country of Object.keys(groups)) {
    if (countries && !countries.includes(country)) continue;
    const items = groups[country];
    const overwrite = items.filter(d => byName[d.name] && byName[d.name] !== d.parentcategories);
    console.log(`[seed-db] ${country}: ${items.length} 条` + (overwrite.length ? `，覆盖已存在: ${overwrite.map(d => `${d.name}(${byName[d.name]})`).join(' ')}` : ''));
    total += items.length;
    if (dry) continue;
    for (const d of items) {
      await withRetry(() => sql`INSERT INTO categories (name, parentcategories) VALUES (${d.name}, ${d.parentcategories}) ON CONFLICT (name) DO UPDATE SET parentcategories = EXCLUDED.parentcategories`, d.name);
    }
  }
  console.log(`[seed-db] ${dry ? '(dry) ' : ''}完成 ${total} 条`);
}

main().catch(e => { console.error(e.message); process.exit(1); });
