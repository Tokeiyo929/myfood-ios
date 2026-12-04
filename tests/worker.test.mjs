import assert from 'node:assert/strict';
import { before, after, beforeEach, test } from 'node:test';
import { readFile } from 'node:fs/promises';
import { createHmac, createHash, webcrypto } from 'node:crypto';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { SourceTextModule, SyntheticModule, createContext } from 'node:vm';
import { PGlite } from '@electric-sql/pglite';

const source = await readFile(new URL('../src/worker.js', import.meta.url), 'utf8');
const legacyMigration = await readFile(new URL('../migrations/legacy.sql', import.meta.url), 'utf8');
const env = { DATABASE_URL: 'postgres://test', COS_SECRET_ID: 'test-id', COS_SECRET_KEY: 'test-secret', COS_BUCKET: 'test-123', COS_REGION: 'test-region', CLEANUP_TOKEN: 'test-cleanup', GITHUB_TOKEN: 'test-github' };
let db, app, queries, requests, errors, remote, now;

async function loadWorker() {
  const query = async (text, params = []) => {
    queries.push(text);
    return (await db.query(text, params)).rows;
  };
  const sql = (parts, ...params) => query(parts.reduce((text, part, i) => text + (i ? `$${i}` : '') + part, ''), params);
  sql.query = query;
  const context = createContext({ Request, Response, URL, URLSearchParams, TextEncoder, Uint8Array, DataView, AbortController, crypto: webcrypto, setTimeout, clearTimeout,
    Date: class extends Date { static now() { return now; } },
    console: { log() {}, error(error) { errors.push(error); } },
    fetch: async (url, options = {}) => { requests.push({ url: String(url), ...options }); return remote(String(url), options); },
  });
  const module = new SourceTextModule(source, { context });
  // The worker imports node:crypto for the Bilibili wbi MD5 signature; route
  // that specifier to the real host crypto so signature assertions can mirror
  // it, and keep the neon stub for the database shim.
  await module.link(specifier => specifier === 'node:crypto'
    ? new SyntheticModule(['createHash'], function () { this.setExport('createHash', createHash); }, { context })
    : new SyntheticModule(['neon'], function () { this.setExport('neon', () => sql); }, { context }));
  await module.evaluate();
  return module.namespace.default;
}

before(async () => { db = new PGlite(); await db.waitReady; });
after(async () => { await db.close(); });
beforeEach(async () => {
  await db.exec('DROP SCHEMA public CASCADE; CREATE SCHEMA public;');
  queries = []; requests = []; errors = [];
  now = Date.now();
  remote = () => { throw new Error('Unexpected external request'); };
  app = await loadWorker();
});

async function call(path, method = 'GET', body, headers = {}) {
  const response = await app.fetch(new Request(`https://test.invalid${path}`, {
    method, headers: { 'Content-Type': 'application/json', ...headers },
    body: body === undefined ? undefined : JSON.stringify(body),
  }), env);
  return { status: response.status, body: response.status === 204 ? null : await response.json(), headers: response.headers };
}
function food(overrides = {}) {
  return { name: '泡芙🍰', brand_name: '测试', price: [12.5, 9.9], categories: ['甜品'], ingredients: ['奶油', { name: '鸡蛋' }], flavors: [{ name: '甜', level: 50 }], preference: '推荐吃', worth_it: true, freshness: '日清', comment: ['第一条'], image_path: '', image_metadata: {}, client_key: 'test-food', ...overrides };
}
async function create(overrides) {
  const result = await call('/api/foods', 'POST', food(overrides));
  assert.equal(result.status, 200, JSON.stringify(errors));
  assert.ok(result.body.id > 0);
  return result.body.id;
}

test('config and version need no database; version is cached', async () => {
  remote = () => Response.json({ tag_name: 'ipa-123' });
  const config = await call('/api/config');
  assert.equal(config.body.image.max_dimension, 640);
  assert.equal(config.body.image.quality, 0.5);
  assert.equal(config.body.preferences.good.value, '偏好吃');
  assert.deepEqual(config.body.freshness, ['日清', '短保', '冻转鲜', '长保']);
  assert.deepEqual((await call('/api/version')).body, { build: 123, tag: 'ipa-123' });
  await call('/api/version');
  assert.equal(requests.length, 1);
  assert.equal(requests[0].headers.Authorization, 'Bearer test-github');
  assert.equal(queries.length, 0);
});

test('music catalog exposes remote Bilibili metadata without media blobs', async () => {
  const result = await call('/api/music/tracks');
  assert.equal(result.status, 200, JSON.stringify(errors));
  // The embedded seed carries the full catalog of one Bilibili uploader
  // (tests/fetch_space_catalog.py in youtube-music-ios) plus manually added
  // tracks; keep this count in sync when the seed changes.
  assert.equal(result.body.items.length, 63);
  const item = result.body.items[0];
  assert.match(item.bvid, /^BV[0-9A-Za-z]{10}$/);
  assert.match(item.bilibili_url, new RegExp(`bilibili\\.com\\/video\\/${item.bvid}`));
  assert.match(item.cover_url, /hdslb\.com/);
  assert.ok(item.cid > 0);
  assert.equal(item.audio_url, '');
  assert.equal(item.video_url, '');
  assert.equal(item.lyrics_url, '');
  assert.equal(item.subtitle_url.startsWith('https://'), true);
});

test('music stream endpoint returns signed Bilibili URLs without storing media', async () => {
  const catalog = (await call('/api/music/tracks')).body.items[0];
  remote = (url) => url.includes('/x/player/playurl') ? Response.json({ code: 0, data: { dash: { audio: [{ baseUrl: 'https://cdn.example/audio.m4s' }], video: [{ baseUrl: 'https://cdn.example/video.m4s' }] } } }) : new Response(null, { status: 404 });
  const result = await call(`/api/music/tracks/${catalog.bvid}/stream`);
  assert.equal(result.status, 200, JSON.stringify(errors));
  assert.equal(result.body.audio_url, 'https://cdn.example/audio.m4s');
  assert.equal(result.body.video_url, 'https://cdn.example/video.m4s');
  assert.ok(requests.some(item => item.url.includes('api.bilibili.com/x/player/playurl')));
});

test('local play counts: report increments, reads back, rejects junk', async () => {
  const catalog = (await call('/api/music/tracks')).body.items[0];
  assert.equal(catalog.play_count, 0, 'fresh seed starts at zero plays');

  const first = await call('/api/music/plays', 'POST', { bvid: catalog.bvid });
  assert.equal(first.status, 200, JSON.stringify(errors));
  assert.equal(first.body.bvid, catalog.bvid);
  assert.equal(first.body.play_count, 1);
  // The user's own listening count accumulates across repeats.
  await call('/api/music/plays', 'POST', { bvid: catalog.bvid });
  const second = (await call('/api/music/tracks')).body.items.find(item => item.bvid === catalog.bvid);
  assert.equal(second.play_count, 2, 'track list must expose the local tally');
  // Other tracks stay untouched.
  const others = (await call('/api/music/tracks')).body.items.filter(item => item.bvid !== catalog.bvid);
  assert.ok(others.every(item => item.play_count === 0));

  assert.equal((await call('/api/music/plays', 'POST', { bvid: 'not-a-bvid' })).status, 400);
  assert.equal((await call('/api/music/plays', 'POST', {})).status, 400);
  assert.equal((await call('/api/music/plays', 'POST', { bvid: 'BVzzzzzzzzzz' })).status, 404);
});

test('music search proxies wbi-signed Bilibili results with normalized fields', async () => {
  // Frozen clock pins the signed query; the w_rid/mixin constants below are
  // precomputed from the public algorithm for the mocked nav keys, so a typo
  // in the worker's permutation table fails this test instead of production.
  now = 1700000000000;
  // Missing keyword never reaches Bilibili.
  assert.equal((await call('/api/music/search')).status, 400);
  assert.equal(requests.length, 0);
  remote = (url) => {
    if (url.includes('/x/frontend/finger/spi')) return Response.json({ code: 0, data: { b_3: 'buvid-3', b_4: 'buvid-4' } });
    if (url.includes('/x/web-interface/nav')) return Response.json({ code: 0, data: { wbi_img: { img_url: 'https://i0.hdslb.com/bfs/wbi/7214906d9f0a4b32a7fcf4b5950d90ac.png', sub_url: 'https://i0.hdslb.com/bfs/wbi/493e9c9cfc8d43bfa69b8a1f9e0b57bd.png' } } });
    if (url.includes('/x/web-interface/search/type')) return Response.json({ code: 0, data: { result: [
      { bvid: 'BV1abc', title: '<em class="keyword">歌</em>名', author: 'UP主', duration: '4:6', pic: '//i2.hdslb.com/bfs/a.jpg', play: 123 },
      { bvid: 'BV1def', title: '纯文本', author: '', duration: '1:2:3', pic: 'https://i0.hdslb.com/bfs/b.jpg', play: 0 },
      { title: '直播间', duration: 'x', pic: '' },
    ] } });
    return new Response(null, { status: 404 });
  };
  const result = await call('/api/music/search?keyword=' + encodeURIComponent('歌 名'));
  assert.equal(result.status, 200, JSON.stringify(errors));
  assert.equal(result.body.total, 2, 'rows without a bvid (live rooms etc.) drop out');
  assert.deepEqual(result.body.items[0], { bvid: 'BV1abc', title: '歌名', author: 'UP主', duration_seconds: 246, cover: 'https://i2.hdslb.com/bfs/a.jpg', play: 123 });
  assert.equal(result.body.items[1].duration_seconds, 3723, 'h:mm:ss durations parse fully');
  const search = requests.find(item => item.url.includes('/x/web-interface/search/type'));
  assert.ok(search, 'search request reached Bilibili');
  assert.equal(search.headers.Cookie, 'buvid3=buvid-3; buvid4=buvid-4', 'search must ride the buvid cookie');
  assert.match(search.url, /wts=1700000000/);
  const signed = 'keyword=%E6%AD%8C%20%E5%90%8D&page=1&search_type=video&wts=1700000000';
  assert.ok(search.url.includes('w_rid=0012b1a48e5de93175127ca03affdf23'), `w_rid must be md5(${signed}+mixin), got ${search.url}`);
  // spi + nav results are cached per isolate: the second search skips both.
  await call('/api/music/search?keyword=again');
  assert.equal(requests.filter(item => item.url.includes('/x/frontend/finger/spi')).length, 1);
  assert.equal(requests.filter(item => item.url.includes('/x/web-interface/nav')).length, 1);
  // An hour later the wbi keys refetch (they rotate daily upstream).
  now += 60 * 60 * 1000;
  await call('/api/music/search?keyword=again');
  assert.equal(requests.filter(item => item.url.includes('/x/web-interface/nav')).length, 2);
  // Upstream failure degrades to 502 rather than crashing the handler.
  remote = (url) => url.includes('/x/web-interface/search/type') ? new Response(null, { status: 412 }) : Response.json({ code: 0, data: {} });
  assert.equal((await call('/api/music/search?keyword=x')).status, 502);
});

test('music view resolves playback cid and pages for off-catalog videos', async () => {
  remote = (url) => url.includes('/x/web-interface/view') ? Response.json({ code: 0, data: { bvid: 'BV1abc', title: '标题', owner: { name: 'UP' }, pic: '//i0.hdslb.com/x.jpg', duration: 246, cid: 999, pages: [{ page: 1, cid: 999, part: '第一P', duration: 246 }, { page: 2, cid: 1000, part: '第二P', duration: 120 }] } }) : new Response(null, { status: 404 });
  const ok = await call('/api/music/view?bvid=BV1abc');
  assert.equal(ok.status, 200, JSON.stringify(errors));
  assert.equal(ok.body.cid, 999);
  assert.equal(ok.body.author, 'UP');
  assert.equal(ok.body.cover, 'https://i0.hdslb.com/x.jpg');
  assert.deepEqual(ok.body.pages[1], { page: 2, cid: 1000, title: '第二P', duration_seconds: 120 });
  assert.equal((await call('/api/music/view?bvid=nope')).status, 400);
  remote = () => new Response(null, { status: 503 });
  assert.equal((await call('/api/music/view?bvid=BV1abc')).status, 502);
});

test('music stream accepts off-catalog videos via cid override', async () => {
  remote = (url) => url.includes('/x/player/playurl') ? Response.json({ code: 0, data: { dash: { audio: [{ baseUrl: 'https://cdn.example/a.m4s' }], video: [{ baseUrl: 'https://cdn.example/v.m4s' }] } } }) : new Response(null, { status: 404 });
  // A search result has no catalog row: the view-resolved cid overrides.
  const off = await call('/api/music/tracks/BV1notindb/stream?cid=44024401116');
  assert.equal(off.status, 200, JSON.stringify(errors));
  assert.equal(off.body.cid, 44024401116);
  assert.equal(off.body.duration_seconds, null, 'off-catalog rows carry no seeded duration');
  assert.ok(requests.find(item => item.url.includes('cid=44024401116')));
  // Catalog rows keep their own cid even when an override is passed.
  const catalog = (await call('/api/music/tracks')).body.items[0];
  const same = await call(`/api/music/tracks/${catalog.bvid}/stream?cid=1`);
  assert.equal(same.body.cid, catalog.cid);
  assert.equal(same.body.duration_seconds, catalog.duration_seconds);
  // No row and no override keeps the old 404 contract.
  assert.equal((await call('/api/music/tracks/BV1notindb/stream')).status, 404);
});

test('version refresh retains stale cache only after a successful fetch', async () => {
  remote = () => new Response(null, { status: 403 });
  assert.equal((await call('/api/version')).status, 500);
  remote = () => Response.json({ tag_name: 'ipa-123' });
  assert.equal((await call('/api/version')).body.build, 123);
  now += 10 * 60 * 1000;
  remote = () => new Response(null, { status: 403 });
  assert.equal((await call('/api/version')).body.build, 123);
  remote = () => Response.json({ tag_name: 'ipa-124' });
  assert.equal((await call('/api/version')).body.build, 124);
});

test('CORS preflight permits deletion and protected cleanup', async () => {
  const result = await call('/api/foods/1', 'OPTIONS');
  assert.equal(result.status, 204);
  assert.match(result.headers.get('Access-Control-Allow-Methods'), /DELETE/);
  assert.match(result.headers.get('Access-Control-Allow-Headers'), /x-cleanup-token/i);
});

test('food create/read, client_key idempotency and DELETE', async () => {
  const id = await create();
  assert.equal(await create({ name: '重试不覆盖' }), id);
  const result = await call(`/api/foods/${id}`);
  assert.equal(result.status, 200);
  assert.equal(result.body.name, '泡芙🍰');
  assert.deepEqual(result.body.price, [12.5, 9.9]);
  assert.deepEqual(result.body.ingredients, ['奶油', { name: '鸡蛋' }]);
  assert.equal(result.body.worth_it, 'yes');
  assert.equal(result.body.freshness, '日清');
  assert.equal(result.body.origin_country, '');
  assert.equal(result.body.manufacturer, '');
  assert.equal(result.body.repurchase, 0);
  assert.equal(result.body.modify_at.length, 1);
  assert.equal((await call(`/api/foods/${id}`, 'DELETE')).status, 200);
  assert.equal((await call(`/api/foods/${id}`)).status, 404);
});

test('partial PATCH and legacy comment PATCH preserve omitted fields', async () => {
  const id = await create();
  for (const body of [{ fields: { image_path: '', image_metadata: { latitude: 0 } } }, { comment: ['旧接口追加🍰'] }]) {
    assert.equal((await call(`/api/foods/${id}`, 'PATCH', body)).status, 200);
  }
  const result = (await call(`/api/foods/${id}`)).body;
  assert.deepEqual(result.price, [12.5, 9.9]);
  assert.equal(result.preference, '推荐吃');
  assert.deepEqual(result.categories, ['甜品']);
  assert.deepEqual(result.comment, ['旧接口追加🍰']);
  assert.equal(result.freshness, '日清');
  assert.equal(result.modify_at.length, 1);
  assert.equal((await call(`/api/foods/${id}`, 'PATCH', { fields: { worth_it: false, price: [null, 3] } })).status, 200);
  assert.equal((await call(`/api/foods/${id}`)).body.worth_it, 'no');
  assert.equal((await call(`/api/foods/${id}`, 'PATCH', { fields: { worth_it: null } })).status, 200);
  assert.equal((await call(`/api/foods/${id}`)).body.worth_it, '');
  assert.equal((await call(`/api/foods/${id}`, 'PATCH', { fields: { freshness: '长保' } })).status, 200);
  assert.equal((await call(`/api/foods/${id}`)).body.freshness, '长保');
  assert.equal((await call(`/api/foods/${id}`, 'PATCH', { fields: { freshness: '' } })).status, 200);
  assert.equal((await call(`/api/foods/${id}`)).body.freshness, '');
  assert.equal((await call(`/api/foods/${id}`, 'PATCH', { fields: { freshness: null } })).status, 200);
  assert.equal((await call(`/api/foods/${id}`)).body.freshness, '');
  assert.equal((await call(`/api/foods/${id}`, 'PATCH', { fields: { origin_country: '日本', manufacturer: '明治株式会社' } })).status, 200);
  assert.equal((await call(`/api/foods/${id}`)).body.origin_country, '日本');
  assert.equal((await call(`/api/foods/${id}`)).body.manufacturer, '明治株式会社');
  assert.equal((await call(`/api/foods/${id}`, 'PATCH', { fields: { origin_country: '' } })).status, 200);
  assert.equal((await call(`/api/foods/${id}`)).body.origin_country, '');
  assert.equal((await call(`/api/foods/${id}`, 'PATCH', { fields: { origin_country: 1 } })).status, 400);
});

test('rank-only PATCH does not count as repurchase; other saves append today once', async () => {
  const id = await create();
  await db.query('UPDATE foods SET modify_at = $1 WHERE id = $2', [JSON.stringify(['2020-01-01']), id]);
  assert.equal((await call(`/api/foods/${id}`, 'PATCH', { fields: { category_rank: { 甜品: 2 } } })).status, 200);
  let result = (await call(`/api/foods/${id}`)).body;
  assert.deepEqual(result.modify_at, ['2020-01-01']);
  assert.deepEqual(result.category_rank, { 甜品: 2 });
  for (let i = 0; i < 2; i++) await call(`/api/foods/${id}`, 'PATCH', { fields: { comment: ['再吃'] } });
  result = (await call(`/api/foods/${id}`)).body;
  assert.equal(result.modify_at.length, 2);
  assert.equal(result.repurchase, 1);
});

test('foods filters search strings/objects, region and today; pagination keeps total on empty page', async () => {
  await call('/api/categories', 'POST', { items: [{ name: '甜品', parentcategories: '法国' }] });
  const id = await create();
  const old = await create({ name: '咸菜', client_key: 'other', categories: [] });
  await db.query('UPDATE foods SET modify_at = $1 WHERE id = $2', ['["2020-01-01"]', old]);
  for (const search of ['泡芙', '测试', '奶油', '鸡蛋']) {
    const result = await call(`/api/foods?search=${encodeURIComponent(search)}`);
    assert.equal(result.body.total, search === '测试' || search === '奶油' || search === '鸡蛋' ? 2 : 1);
  }
  assert.equal((await call('/api/foods?category=法国')).body.total, 1);
  assert.equal((await call('/api/foods?today=1')).body.total, 1);
  assert.equal((await call('/api/foods?search=鸡蛋&category=法国&today=1')).body.total, 1);
  let start = queries.length;
  const missing = await call('/api/foods?search=不存在');
  assert.deepEqual(missing.body, { items: [], total: 0 });
  assert.equal(queries.length - start, 1);
  const page = await call('/api/foods?page=99&limit=1');
  assert.equal(page.body.total, 2);
  assert.deepEqual(page.body.items, []);
  start = queries.length;
  const first = (await call('/api/foods?limit=1')).body.items[0];
  assert.equal(queries.length - start, 1);
  assert.doesNotMatch(queries[start], /ILIKE/i);
  assert.equal(first.name, '泡芙🍰');
  assert.equal(first.freshness, '日清');
  assert.equal('total' in first, false);
  await db.query('UPDATE foods SET manufacturer = $1 WHERE id = $2', ['明治', old]);
  assert.equal((await call('/api/foods?search=明治')).body.total, 1);
  assert.equal((await call(`/api/foods/${id}`, 'PATCH', { fields: { origin_country: '日本' } })).status, 200);
  assert.equal((await call('/api/foods?search=日本')).body.total, 1);
});

test('categories and ingredients upsert, search and pagination', async () => {
  assert.equal((await call('/api/categories', 'POST', { items: [{ name: '甜品', parentcategories: '法国' }] })).body.processed, 1);
  await call('/api/categories', 'POST', { items: [{ name: '甜品', parentcategories: '意大利' }] });
  assert.equal((await call('/api/categories')).body.items[0].parentcategories, '意大利');
  assert.equal((await call('/api/categories', 'POST', { items: [{ name: '不应部分写入' }, null] })).status, 400);
  assert.equal((await call('/api/categories')).body.items.length, 1);
  const first = await call('/api/ingredients', 'POST', { name: ' 奶油 ' });
  assert.equal(first.status, 201);
  assert.deepEqual((await call('/api/ingredients', 'POST', { name: '奶油' })).body, first.body);
  const list = await call('/api/ingredients?search=奶&page=2&limit=1');
  assert.equal(list.body.total, 1);
  assert.deepEqual(list.body.items, []);
});

test('bootstrap coalesces concurrent requests and does not migrate existing data', async () => {
  const results = await Promise.all([call('/api/categories'), call('/api/ingredients'), call('/api/tracks/days')]);
  assert.ok(results.every(result => result.status === 200), JSON.stringify(errors));
  assert.equal(queries.filter(query => query.startsWith('DO $schema$')).length, 1);
  const schema = queries.find(query => query.startsWith('DO $schema$'));
  assert.match(schema, /ALTER TABLE foods ADD COLUMN IF NOT EXISTS freshness/);
  assert.match(schema, /ALTER TABLE foods ADD COLUMN IF NOT EXISTS origin_country/);
  assert.match(schema, /ALTER TABLE foods ADD COLUMN IF NOT EXISTS manufacturer/);
  assert.equal(queries.some(query => /UPDATE foods|UPDATE quotes/.test(query)), false);
  app = await loadWorker(); // A new Cloudflare isolate against the same current database.
  assert.equal((await call('/api/foods')).status, 200);
  assert.equal(queries.filter(query => query.startsWith('DO $schema$')).length, 2);
});

test('failed bootstrap can be retried after database is repaired', async () => {
  await db.exec('CREATE TABLE foods (id SERIAL PRIMARY KEY);');
  assert.equal((await call('/api/foods')).status, 500);
  await db.exec('DROP TABLE foods;');
  assert.equal((await call('/api/foods')).status, 200);
});

test('explicit legacy migration preserves dates, prices and idempotency; rerun is safe', async () => {
  const cli = spawnSync(process.execPath, [fileURLToPath(new URL('../scripts/migrate-db.js', import.meta.url))], {
    env: { ...process.env, DATABASE_URL: '' }, encoding: 'utf8',
  });
  assert.equal(cli.status, 1);
  assert.match(cli.stderr, /DATABASE_URL required/);
  await db.exec(`CREATE TABLE foods (id SERIAL PRIMARY KEY, name VARCHAR(255) NOT NULL, brand_name VARCHAR(255) NOT NULL DEFAULT '', price NUMERIC(10,2), categories TEXT NOT NULL DEFAULT '[]', ingredients TEXT NOT NULL, flavors TEXT NOT NULL, preference VARCHAR(32) NOT NULL, created_at TIMESTAMP NOT NULL DEFAULT now(), repurchase_count INT NOT NULL DEFAULT 0, image_path VARCHAR(500) NOT NULL DEFAULT '', image_metadata TEXT NOT NULL DEFAULT '{}', client_key VARCHAR(64) NOT NULL DEFAULT '');
    INSERT INTO foods (name, price, ingredients, flavors, preference, created_at, client_key) VALUES ('旧记录', 12.5, '[]', '[]', '推荐吃', '2020-01-01', 'duplicate'), ('重复key但保留记录', NULL, '[]', '[]', '偏好吃', '2020-01-02', 'duplicate');
    CREATE TABLE quotes (id SERIAL PRIMARY KEY, text TEXT NOT NULL, note TEXT NOT NULL DEFAULT '', created_at TIMESTAMPTZ NOT NULL DEFAULT now());
    INSERT INTO quotes (text) VALUES ('旧摘抄');
    CREATE TABLE cleanup_log (id SERIAL PRIMARY KEY, ran_at TIMESTAMPTZ DEFAULT now(), cos_count INT, db_count INT, orphan_count INT, deleted_keys TEXT[]);
    INSERT INTO cleanup_log (cos_count, db_count, orphan_count, deleted_keys) VALUES (1, 1, 0, '{}');`);
  await db.exec(legacyMigration);
  await db.exec(legacyMigration);
  const list = await call('/api/foods');
  assert.equal(list.status, 200, JSON.stringify(errors));
  assert.equal(list.body.total, 2);
  const first = (await call('/api/foods/1')).body;
  assert.deepEqual(first.price, [12.5, null]);
  assert.deepEqual(first.modify_at, ['2020-01-01']);
  assert.equal(first.freshness, '');
  assert.equal((await call('/api/foods/2')).body.price, null);
  assert.equal(await create({ client_key: 'duplicate' }), 1);
  assert.equal((await call('/api/quotes')).body.items[0].text, '旧摘抄');
  const log = (await db.query("SELECT 1 FROM information_schema.tables WHERE table_name = 'cleanup_log'")).rows;
  assert.equal(log.length, 0, 'legacy migration should drop the obsolete cleanup_log table');
  // Early JSONB writers stored empty arrays before normalizing them to SQL NULL.
  for (const price of ['[]', '[null,null]']) {
    await db.query('UPDATE foods SET price = $1 WHERE id = 1', [price]);
    assert.equal((await call('/api/foods/1')).body.price, null);
  }
});

for (const price of [null, '', [], [null, null], [null, 3], [5], 7, ['12.5', '8'], undefined]) {
  test(`price roundtrip ${JSON.stringify(price)}`, async () => {
    const item = food({ price });
    const { body, status } = await call('/api/foods', 'POST', item);
    assert.equal(status, 200);
    const expected = price == null || price === '' || Array.isArray(price) && price.every(x => x == null) ? null
      : Array.isArray(price) ? [price[0] == null ? null : Number(price[0]), price[1] == null ? null : Number(price[1])] : [price, null];
    assert.deepEqual((await call(`/api/foods/${body.id}`)).body.price, expected);
  });
}
for (const price of [-1, 'NaN', true, {}, [false, 2], [1, 2, 3]]) {
  test(`invalid price rejected ${JSON.stringify(price)}`, async () => {
    assert.equal((await call('/api/foods', 'POST', food({ price }))).status, 400);
  });
}

test('invalid PATCH, IDs and request bodies never alter food', async () => {
  const id = await create();
  for (const fields of [{}, { preference: 60 }, { categories: null }, { price: -1 }, { image_metadata: [] }, { category_rank: null }, { worth_it: 'yes' }, { freshness: '隔夜' }, { freshness: 1 }, { name: null }]) {
    assert.equal((await call(`/api/foods/${id}`, 'PATCH', { fields })).status, 400, JSON.stringify(fields));
  }
  assert.equal((await call('/api/foods', 'POST', food({ freshness: '隔夜' }))).status, 400);
  assert.equal((await call(`/api/foods/${id}`)).body.name, '泡芙🍰');
  for (const suffix of ['0', '-1', 'x', '1.2']) assert.equal((await call(`/api/foods/${suffix}`)).status, 400);
  for (const path of ['/api/foods', '/api/categories', '/api/ingredients', '/api/quotes', '/api/tracks']) {
    assert.equal((await call(path, 'POST', null)).status, 400, path);
  }
});

test('track batches, sorted day read and day counts', async () => {
  const points = [{ lat: 0, lng: 0, ts: Date.UTC(2026, 10, 9, 2), acc: null }, { lat: 21.03, lng: 105.85, ts: Date.UTC(2026, 10, 9, 1), acc: 5 }];
  assert.equal((await call('/api/tracks', 'POST', { points })).body.inserted, 2);
  const result = await call('/api/tracks?day=2026-11-09');
  assert.equal(result.body.points.length, 2);
  assert.equal(Number(result.body.points[0].ts), points[1].ts);
  assert.deepEqual((await call('/api/tracks/days')).body.days, [{ day: '2026-11-09', points: 2 }]);
  for (const body of [{ points: [] }, { points: [null] }, { points: [{ lat: 91, lng: 1, ts: 1 }] }, { points: [{ lat: 1, lng: 1, ts: 1, acc: -1 }] }, { points: Array(501).fill(points[0]) }]) {
    assert.equal((await call('/api/tracks', 'POST', body)).status, 400);
  }
  // tz 按客户端本地时区切日（GPX 模型：点存 UTC，日由消费端推导）；UTC+8 的 UTC 17:00 属于本地次日
  const tzPoint = [{ lat: 2, lng: 2, ts: Date.UTC(2026, 10, 8, 17), acc: 5 }];
  assert.equal((await call('/api/tracks', 'POST', { points: tzPoint })).body.inserted, 1);
  assert.equal((await call('/api/tracks?day=2026-11-09&tz=480')).body.points.length, 3);
  assert.equal((await call('/api/tracks?day=2026-11-09')).body.points.length, 2);
  assert.equal((await call('/api/tracks?day=2026-11-09&tz=abc')).body.points.length, 2);
  assert.deepEqual((await call('/api/tracks/days?tz=480')).body.days, [{ day: '2026-11-09', points: 3 }]);
});

test('quote create/list/delete and stable client_key', async () => {
  const body = { text: ' 摘抄中文🍰 ', note: ' 注释 ', client_key: 'quote-key' };
  const first = await call('/api/quotes', 'POST', body);
  assert.equal(first.status, 201);
  assert.equal((await call('/api/quotes', 'POST', body)).body.id, first.body.id);
  const list = (await call('/api/quotes')).body;
  assert.equal(list.total, 1);
  assert.equal(list.items[0].text, '摘抄中文🍰');
  // day 带分钟且按客户端时区偏移：UTC 12:30 在东八区显示 20:30
  await db.query("INSERT INTO quotes (text, created_at) VALUES ('时区摘抄', '2026-11-13 12:30+00')");
  assert.match(list.items[0].day, /^\d{4}-\d{2}-\d{2} \d{2}:\d{2}$/);
  const shifted = (await call('/api/quotes?tz=480')).body.items.find(q => q.text === '时区摘抄');
  assert.equal(shifted.day, '2026-11-13 20:30');
  const utc = (await call('/api/quotes')).body.items.find(q => q.text === '时区摘抄');
  assert.equal(utc.day, '2026-11-13 12:30');
  assert.equal((await call(`/api/quotes/${first.body.id}`, 'DELETE')).status, 200);
  assert.equal((await call(`/api/quotes/${utc.id}`, 'DELETE')).status, 200);
  assert.equal((await call('/api/quotes')).body.total, 0);
  assert.equal((await call('/api/quotes', 'POST', { text: 'x'.repeat(2001) })).status, 400);
});

// Build TIFF entries, including zero coordinates and both byte orders, without binary fixtures.
function exifImage(heic = false, little = true, coordinates = [21, 1, 48, 105, 51, 0]) {
  const tiff = new Uint8Array(190), view = new DataView(tiff.buffer);
  view.setUint16(0, little ? 0x4949 : 0x4d4d);
  const u16 = (offset, value) => view.setUint16(offset, value, little);
  const u32 = (offset, value) => view.setUint32(offset, value, little);
  u16(2, 42); u32(4, 8); u16(8, 2);
  function entry(offset, tag, type, count, value) { u16(offset, tag); u16(offset + 2, type); u32(offset + 4, count); u32(offset + 8, value); }
  entry(10, 0x9003, 2, 20, 110); entry(22, 0x8825, 4, 1, 40);
  u16(40, 4);
  entry(42, 1, 2, 2, 0); tiff[50] = 83;
  entry(54, 2, 5, 3, 130);
  entry(66, 3, 2, 2, 0); tiff[74] = 87;
  entry(78, 4, 5, 3, 154);
  tiff.set(new TextEncoder().encode('2024:05:14 23:43:51\0'), 110);
  for (let i = 0; i < 6; i++) { u32(130 + i * 8, coordinates[i]); u32(134 + i * 8, 1); }
  const payload = Buffer.concat([Buffer.from('Exif\0\0'), tiff]);
  if (heic) return Buffer.concat([Buffer.from([0, 0, 0, 12]), Buffer.from('ftypheic'), payload]);
  const header = Buffer.from([255, 216, 255, 225, 0, 0]);
  header.writeUInt16BE(payload.length + 2, 4);
  return Buffer.concat([header, payload, Buffer.from([255, 217])]);
}
async function upload(bytes, type = 'image/jpeg') {
  const form = new FormData(); form.set('image', new Blob([bytes], { type }), 'photo.jpg');
  const response = await app.fetch(new Request('https://test.invalid/api/upload', { method: 'POST', body: form }), env);
  return { status: response.status, body: await response.json() };
}

function verifyCosSignature(url, method, authorization) {
  const parsed = new URL(url), params = new URLSearchParams(authorization || parsed.search);
  const time = params.get('q-sign-time');
  const hash = createHash('sha1').update(`${method}\n${decodeURI(parsed.pathname)}\n\nhost=${parsed.host}\n`).digest('hex');
  const signKey = createHmac('sha1', env.COS_SECRET_KEY).update(time).digest('hex');
  const expected = createHmac('sha1', signKey).update(`sha1\n${time}\n${hash}\n`).digest('hex');
  assert.equal(params.get('q-signature'), expected);
  return time.split(';').map(Number);
}

test('upload parses JPEG/HEIC EXIF and GPS, preserves COS signing and timeout', async () => {
  remote = (url, options) => {
    const [start, end] = verifyCosSignature(url, 'put', options.headers.Authorization);
    assert.equal(end - start, 3600);
    assert.ok(options.signal instanceof AbortSignal);
    return new Response(null, { status: 200 });
  };
  for (const [heic, little] of [[false, true], [false, false], [true, true]]) {
    const result = await upload(exifImage(heic, little), heic ? 'image/heic' : 'image/jpeg');
    assert.equal(result.status, 200);
    assert.match(result.body.path, /^myfood\/.+\.jpg$/);
    assert.equal(result.body.metadata.taken_at, '2024:05:14 23:43:51');
    assert.ok(Math.abs(result.body.metadata.latitude + 21.03) < 1e-9);
    assert.ok(Math.abs(result.body.metadata.longitude + 105.85) < 1e-9);
  }
  const zero = (await upload(exifImage(false, true, [0, 0, 0, 0, 0, 0]))).body.metadata;
  assert.equal(zero.latitude, 0); assert.equal(zero.longitude, 0);
  assert.deepEqual((await upload(new Uint8Array([255, 216, 255, 225, 0, 0]))).body.metadata, {});
  assert.equal((await upload(new Uint8Array([1]), 'text/plain')).status, 400);
  assert.equal((await upload(new Uint8Array(20 * 1024 * 1024 + 1))).status, 413);
  remote = () => new Response(null, { status: 403 });
  assert.equal((await upload(exifImage())).status, 500);
});

test('truncated EXIF never rejects uploads or invents metadata', async () => {
  remote = () => new Response(null, { status: 200 });
  for (const heic of [false, true]) {
    const bytes = exifImage(heic);
    for (let length = 0; length < bytes.length; length += 7) {
      const result = await upload(bytes.subarray(0, length));
      assert.equal(result.status, 200, `heic=${heic}, length=${length}`);
      const metadata = result.body.metadata;
      assert.ok(Object.keys(metadata).every(key => ['taken_at', 'latitude', 'longitude'].includes(key)));
      if ('taken_at' in metadata) assert.equal(metadata.taken_at, '2024:05:14 23:43:51');
      if ('latitude' in metadata) {
        assert.ok(Math.abs(metadata.latitude + 21.03) < 1e-9);
        assert.ok(Math.abs(metadata.longitude + 105.85) < 1e-9);
      }
    }
  }
  const bytes = exifImage();
  // Zero denominator invalidates GPS, while the independent date remains useful.
  bytes.writeUInt32LE(0, 12 + 134);
  const result = await upload(bytes);
  assert.deepEqual(result.body.metadata, { taken_at: '2024:05:14 23:43:51' });
});

test('food signed image URLs last seven days', async () => {
  const id = await create({ image_path: 'myfood/photo.jpg' });
  const url = (await call(`/api/foods/${id}`)).body.image_path;
  const [start, end] = verifyCosSignature(url, 'get');
  assert.equal(end - start, 604800);
});

test('stats isolate external failures and cache paginated COS counts', async () => {
  await create({ image_path: 'myfood/used.jpg' });
  remote = (url) => url.includes('monitor.tencentcloudapi.com') ? Response.json({ Response: { DataPoints: [{ Values: [10] }] } })
    : new Response(`<ListBucketResult><Contents><Key>myfood/${url.includes('marker=') ? 'orphan' : 'used'}.jpg</Key></Contents><IsTruncated>${!url.includes('marker=')}</IsTruncated></ListBucketResult>`);
  const result = (await call('/api/stats')).body;
  assert.equal(result.foods, 1); assert.equal(result.photos, 2); assert.equal(result.photos_db, 1); assert.equal(result.orphan, 1);
  assert.deepEqual(result.traffic, [{ Values: [10] }]);
  for (const request of requests.filter(r => !r.url.includes('monitor.'))) verifyCosSignature(request.url, 'get');
  await call('/api/stats');
  assert.equal(requests.filter(r => !r.url.includes('monitor.')).length, 2);
  remote = () => { throw new Error('offline'); };
  assert.equal((await call('/api/stats')).body.monitor_error, 'offline');
});

test('cleanup requires token, keeps referenced files and reports failed deletions', async () => {
  await create({ image_path: 'myfood/used.jpg' });
  assert.equal((await call('/api/cos-clean', 'POST')).status, 401);
  remote = (url, options) => {
    if (options.method === 'DELETE') {
      verifyCosSignature(url, 'delete');
      if (url.includes('failed')) throw new Error('network failure');
      return new Response(null, { status: 204 });
    }
    return new Response('<ListBucketResult><Key>myfood/used.jpg</Key><Key>myfood/orphan.jpg</Key><Key>myfood/failed.jpg</Key><IsTruncated>false</IsTruncated></ListBucketResult>');
  };
  const result = await call('/api/cos-clean', 'POST', undefined, { 'x-cleanup-token': env.CLEANUP_TOKEN });
  assert.equal(result.status, 200, JSON.stringify(errors));
  assert.deepEqual(result.body.deleted, ['myfood/orphan.jpg']);
  assert.deepEqual(result.body.failed, ['myfood/failed.jpg']);
  assert.equal(requests.some(r => r.method === 'DELETE' && r.url.includes('used.jpg')), false);
});

test('cleanup refuses stalled COS pagination before deleting anything', async () => {
  remote = () => new Response('<ListBucketResult><Key>myfood/repeat.jpg</Key><IsTruncated>true</IsTruncated></ListBucketResult>');
  const result = await call('/api/cos-clean', 'POST', undefined, { 'x-cleanup-token': env.CLEANUP_TOKEN });
  assert.equal(result.status, 500);
  assert.equal(requests.length, 2);
  assert.equal(requests.some(request => request.method === 'DELETE'), false);
});

test('removed legacy routes return 404 without touching data', async () => {
  for (const path of ['/h5pick', '/api/migrate-regions']) assert.equal((await call(path)).status, 404);
  assert.equal(queries.length, 0);
});
