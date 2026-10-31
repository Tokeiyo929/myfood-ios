// 把 europe-desserts.js 的甜品按国家分批 POST 到 /api/categories（按 name upsert）。
// 用法：
//   node scripts/seed-categories.js --countries 意大利,法国   只推指定国家（分段）
//   node scripts/seed-categories.js --dry                     只打印计划不写入
//   node scripts/seed-categories.js                           全量推送
const DESSERTS = require('./europe-desserts');

const BASE = 'https://myfood-worker.keiyokaze.workers.dev';
const args = process.argv.slice(2);
const dry = args.includes('--dry');
const countriesArg = args.includes('--countries') ? args[args.indexOf('--countries') + 1] : '';

const countries = countriesArg ? countriesArg.split(',').map(s => s.trim()).filter(Boolean) : null;
const groups = {};
DESSERTS.forEach(d => { (groups[d.parentcategories] = groups[d.parentcategories] || []).push(d); });

async function main() {
  const existing = await (await fetch(`${BASE}/api/categories`)).json();
  const byName = {};
  (existing.items || []).forEach(it => { byName[it.name] = it.parentcategories; });

  let total = 0;
  for (const country of Object.keys(groups)) {
    if (countries && !countries.includes(country)) continue;
    const items = groups[country];
    const overwrite = items.filter(d => byName[d.name] && byName[d.name] !== d.parentcategories);
    console.log(`[seed] ${country}: ${items.length} 条` + (overwrite.length ? `，覆盖已存在: ${overwrite.map(d => `${d.name}(${byName[d.name]})`).join(' ')}` : ''));
    total += items.length;
    if (dry) continue;
    const res = await fetch(`${BASE}/api/categories`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ items }),
    });
    const body = await res.json();
    if (!res.ok) { console.error(`[seed] ${country} 失败`, res.status, body); process.exit(1); }
    console.log(`[seed] ${country} done`, body);
  }
  console.log(`[seed] ${dry ? '(dry) ' : ''}共 ${total} 条 / ${Object.keys(countries ? groups : {}).filter(c => !countries || countries.includes(c)).length} 国`);
}

main().catch(e => { console.error(e); process.exit(1); });
