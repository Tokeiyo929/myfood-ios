import assert from 'node:assert/strict';
import { test } from 'node:test';
import { readFile } from 'node:fs/promises';
import { createRequire } from 'node:module';
import { runInNewContext } from 'node:vm';

const require = createRequire(import.meta.url);
const desserts = require('../scripts/europe-desserts.js');
const source = await readFile(new URL('../scripts/seed-categories.js', import.meta.url), 'utf8');

test('dessert names are unique across all 37 countries', () => {
  const countries = new Set(desserts.map(item => item.parentcategories));
  assert.equal(desserts.length, 129);
  assert.equal(new Set(desserts.map(item => item.name)).size, desserts.length);
  assert.equal(countries.size, 37);
});

for (const selected of [null, ['法国', '意大利']]) {
  test(`seed dry-run counts selected countries: ${selected ?? 'all'}`, async () => {
    const logs = [], requests = [];
    await runInNewContext(source, {
      require: () => desserts,
      process: { argv: ['node', 'seed', '--dry', ...(selected ? ['--countries', selected.join(',')] : [])], exit(code) { throw new Error(`exit ${code}`); } },
      console: { log(text) { logs.push(text); }, error(error) { throw error; } },
      fetch: async (url, options) => { requests.push({ url, options }); return { json: async () => ({ items: [] }) }; },
    });
    assert.equal(requests.length, 1);
    assert.equal(requests[0].options, undefined);
    const count = desserts.filter(item => !selected || selected.includes(item.parentcategories)).length;
    assert.equal(logs.at(-1), `[seed] (dry) 共 ${count} 条 / ${selected ? selected.length : 37} 国`);
  });
}
