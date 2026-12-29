import assert from 'node:assert/strict';
import { before, after, beforeEach, test } from 'node:test';
import { readFile } from 'node:fs/promises';
import { createHmac, createHash, webcrypto } from 'node:crypto';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { SourceTextModule, SyntheticModule, createContext } from 'node:vm';
import { PGlite } from '@electric-sql/pglite';

const source = await readFile(new URL('../src/worker.js', import.meta.url), 'utf8');
const retireDirectory = await readFile(new URL('../migrations/drop-categories.sql', import.meta.url), 'utf8');
const legacyMigration = await readFile(new URL('../migrations/legacy.sql', import.meta.url), 'utf8');
const env = { MUSIC_CREATION_LIMIT: { limit: async () => ({ success: true }) }, DATABASE_URL: 'postgres://test', COS_SECRET_ID: 'test-id', COS_SECRET_KEY: 'test-secret', COS_BUCKET: 'test-123', COS_REGION: 'test-region', CLEANUP_TOKEN: 'test-cleanup', GITHUB_TOKEN: 'test-github', PLAYLIST_BACKUP_TOKEN: 'test-backup-token' };
const fakeSession = "Bearer " + "a".repeat(64);
const journalSession = "Bearer " + "b".repeat(64);
env.OWNER_LOGIN = {
  idFromName: name => name,
  get: name => ({
    async fetch(url, options) {
      if (url instanceof Request) {
        return Response.json({ forwarded: new URL(url.url).pathname, name });
      }
      const expected = name === "myfood/v1/journal" ? journalSession : fakeSession;
      const ok = options.headers.Authorization === expected;
      return Response.json({ ok }, { status: ok ? 200 : 401 });
    }
  })
};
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
  await module.link(specifier => {
    assert.equal(specifier, '@neondatabase/serverless');
    return new SyntheticModule(['neon'], function () { this.setExport('neon', () => sql); }, { context });
  });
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
    method, headers: { 'Content-Type': 'application/json', Authorization: path.startsWith('/api/music/') ? '' : fakeSession, ...headers },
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
  assert.deepEqual(config.body.nutritionFlags, ['高糖', '高油', '高蛋白']);
  assert.deepEqual((await call('/api/version')).body, { build: 123, tag: 'ipa-123' });
  await call('/api/version');
  assert.equal(requests.length, 1);
  assert.equal(requests[0].headers.Authorization, 'Bearer test-github');
  assert.equal(queries.length, 0);
});

test('retired music routes keep older clients working without touching the database', async () => {
  assert.deepEqual((await call('/api/music/tracks')).body, { items: [], total: 0 });
  assert.deepEqual((await call('/api/music/plays', 'POST', { bvid: 'BV1d6Et6WE8E' })).body, { retired: true });
  assert.deepEqual(queries, []);
});

test('music sync works without Bilibili, isolates keys and checks revisions', async () => {
  const url = '/api/music/state';
  const state = { library: [{ bvid: 'BV1d6Et6WE8E', cid: 42 }], local_play_counts: { BV1d6Et6WE8E: 7 },
    local_play_seconds: { BV1d6Et6WE8E: 21.75 },
    local_playlists: { commute: ['BV1d6Et6WE8E'] }, local_search_history: ['test'] };
  const auth = { Authorization: 'Bearer ' + 'a'.repeat(64) };
  const other = { Authorization: 'Bearer ' + 'b'.repeat(64) };
  assert.equal((await call('/api/music/session', 'POST', {})).status, 410);
  assert.equal((await call(url)).status, 401);
  assert.equal((await call(url, 'GET', undefined, { Authorization: 'Bearer bad' })).status, 401);
  assert.deepEqual((await call(url, 'GET', undefined, auth)).body, { revision: 0, state: {} });
  for (const key of ['bilibili_sessdata', 'video_gravity', 'local_fav_subscriptions']) {
    assert.equal((await call(url, 'PUT', { revision: 0, state: { ...state, [key]: 'no' } }, auth)).status, 400);
  }
  for (const fields of [{local_play_counts: {BV: 'x'}}, {local_play_seconds: []},
    {local_play_seconds: {BV: -1}}, {local_play_seconds: {BV: '60'}}, {local_play_history: []}, {local_queue_snapshot: {}}]) {
    assert.equal((await call(url, 'PUT', { revision: 0, state: { ...state, ...fields } }, auth)).status, 400);
  }
  assert.equal((await call(url, 'PUT', { revision: 0, state }, auth)).body.revision, 1);
  assert.equal((await call(url, 'PUT', { revision: 0, state }, auth)).status, 409);
  assert.deepEqual((await call(url, 'GET', undefined, auth)).body.state, state);
  assert.equal((await call(url, 'PUT', { revision: 1, state }, auth)).body.revision, 2);
  await db.query("UPDATE music_libraries SET state = jsonb_set(state, '{local_play_counts,BV1d6Et6WE8E}', '12')");
  assert.equal((await call(url, 'PUT', { revision: 2, state }, auth)).status, 409);
  assert.equal((await call(url, 'GET', undefined, auth)).body.state.local_play_counts.BV1d6Et6WE8E, 12);
  assert.deepEqual((await db.query('SELECT video_id, play_count, play_seconds FROM music_library_songs')).rows,
    [{ video_id: 'BV1d6Et6WE8E', play_count: '12', play_seconds: 21.75 }]);
  assert.deepEqual((await db.query('SELECT playlist_name, tracks FROM music_library_playlists')).rows,
    [{ playlist_name: 'commute', tracks: ['BV1d6Et6WE8E'] }]);
  assert.deepEqual((await call(url + '?mid=123', 'GET', undefined, other)).body.state, {});
  assert.equal((await call(url, 'PUT', { revision: 3, state }, other)).status, 409);
  assert.equal((await db.query('SELECT access_hash FROM music_libraries')).rows[0].access_hash,
    createHash('sha256').update('a'.repeat(64)).digest('hex'));
  assert.deepEqual(requests, []);
  assert.deepEqual(errors, []);
});

test('device playback totals are authenticated, cumulative, and idempotent', async () => {
  const url = '/api/music/device-plays';
  const headers = { 'x-backup-token': 'test-backup-token' };
  const video = 'BV1d6Et6WE8E';
  const item = play_count => ({ video_id: video, play_count });
  assert.equal((await call(url, 'POST', { items: [item(4)] })).status, 401);
  assert.equal((await call(url, 'POST', { items: [item(-1)] }, headers)).status, 400);
  assert.equal((await call(url, 'POST', { items: [{ ...item(1), video_id: 'not-a-video' }] }, headers)).status, 400);
  assert.equal(queries.length, 0);

  assert.deepEqual((await call(url, 'POST', { items: [item(4), item(3)] }, headers)).body, { synced: 1 });
  assert.equal((await call(url, 'POST', { items: [item(4), item(2)] }, headers)).status, 200);
  assert.equal((await call(url, 'POST', { items: [item(6)] }, headers)).status, 200);
  assert.equal((await call(url, 'POST', { items: [item(5)] }, headers)).status, 200);
  const result = await db.query('SELECT video_id, play_count FROM music_play_counts');
  assert.deepEqual(result.rows.map(row => [row.video_id, Number(row.play_count)]), [[video, 6]]);
  assert.equal((await db.query("SELECT to_regclass('public.music_tracks') AS old")).rows[0].old, null);
});

test('device playback totals can be read back for the cross-device pull leg', async () => {
  const url = '/api/music/device-plays';
  const headers = { 'x-backup-token': 'test-backup-token' };
  assert.equal((await call(url)).status, 401);
  assert.equal((await call(url, 'GET', undefined, { 'x-backup-token': 'wrong' })).status, 401);
  await call(url, 'POST', { items: [{ video_id: 'BV1d6Et6WE8E', play_count: 2 }] }, headers);
  await call(url, 'POST', { items: [{ video_id: 'BV11113zgENH', play_count: 7 }] }, headers);
  const pulled = await call(url, 'GET', undefined, headers);
  assert.equal(pulled.status, 200);
  assert.deepEqual(pulled.body, { items: [
    { video_id: 'BV11113zgENH', play_count: 7 },
    { video_id: 'BV1d6Et6WE8E', play_count: 2 },
  ] });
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

const since = page => '/api/food-sync?after=' + page.cursor + '&epoch=' + page.epoch;

test('incremental pull is private and only returns changed rows and deletions', async () => {
  assert.equal((await call('/api/food-sync', 'GET', undefined, { Authorization: '' })).status, 401);
  assert.equal((await call('/api/food-sync', 'GET', undefined, { Authorization: journalSession, 'X-Owner-App': 'journal' })).status, 403);
  const a = await create({client_key:'a'}), b = await create({client_key:'b'});
  const first = await call('/api/food-sync');
  assert.equal(first.status, 200, JSON.stringify(errors));
  assert.deepEqual(first.body.items.map(r => r.id), [a,b]);
  assert.deepEqual(first.body.categories, []);
  assert.equal(first.body.cursor, first.body.head);
  assert.equal(first.body.more, false);
  const n = queries.length;
  const idle = (await call(since(first.body))).body;
  assert.equal(queries.length, n + 1);
  assert.deepEqual(idle, {epoch:first.body.epoch, head:first.body.head, cursor:first.body.cursor, more:false, items:[], deleted:[]});
  await call('/api/foods/' + a, 'PATCH', {fields:{comment:['修改一']}});
  await call('/api/foods/' + a, 'PATCH', {fields:{comment:['修改二']}});
  const next = (await call(since(idle))).body;
  assert.deepEqual(next.items.map(r => r.comment), [['修改二']]);
  assert.equal(next.items[0].client_key, undefined);
  assert.equal(next.categories, undefined);
  await call('/api/foods/' + b,'DELETE');
  const last = (await call(since(next))).body;
  assert.deepEqual(last.items, []);
  assert.deepEqual(last.deleted,[b]);
  assert.equal(last.categories,undefined);
  assert.equal((await call(since(last))).body.cursor, last.cursor);
  assert.equal((await call('/api/food-sync?after=3&epoch=old')).status,409);
  assert.equal((await call('/api/food-sync?after=-1')).status,400);
});

test('change cursor survives reload, rollback, rank-only edits and concurrent pagination', async () => {
  await call('/api/food-sync');
  await db.exec("INSERT INTO foods(name, ingredients, flavors, preference) SELECT n::text,'[]','[]','好' FROM generate_series(1,65) n");
  const first = (await call('/api/food-sync')).body;
  assert.equal(first.more,true);
  assert.equal(first.items.length,49);
  const id=first.items[0].id;
  await call('/api/foods/' + id, 'PATCH', {fields:{category_rank:{test:4}}});
  await db.exec("BEGIN; DELETE FROM foods; ROLLBACK;");
  app=await loadWorker();
  const second = (await call(since(first))).body;
  assert.equal(second.more,false);
  assert.equal(second.cursor,first.head+1);
  assert.equal(second.items.at(-1).category_rank.test,4);
  assert.equal(new Set([...first.items,...second.items].map(r=>r.id)).size,65);
  assert.deepEqual(second.deleted,[]);
  assert.equal((await call(since(second))).body.items.length,0);
});

test('first deployment indexes existing foods without changing their fields', async () => {
  const id = await create({name:'已有记录'});
  await db.exec('DROP TABLE food_sync_changes, food_sync_clock');
  app=await loadWorker();
  const result = await call('/api/food-sync');
  assert.equal(result.status,200);
  assert.deepEqual(result.body.items, [(await call('/api/foods/'+id)).body]);
});

test('origin map clients omit the legacy directory and rankings, older clients keep their data', async () => {
  const headers = {'X-Food-View':'origin'};
  const id = await create({origin_country:'福建省福州市'});
  const page = (await call('/api/food-sync','GET',undefined,headers)).body;
  assert.equal(page.skippedDirectory,true);
  assert.equal(page.categories,undefined);
  for (const record of [page.items[0],(await call('/api/foods','GET',undefined,headers)).body.items[0],
                        (await call('/api/foods/'+id,'GET',undefined,headers)).body]) {
    assert.equal(record.origin_country,'福建省福州市');
    assert.equal(record.categories,undefined);
    assert.equal(record.category_rank,undefined);
  }
  assert.equal((await call(since(page),'GET',undefined,headers)).body.items.length,0);
  assert.deepEqual((await call('/api/foods/'+id)).body.categories,['甜品']);
  const created = await create({client_key:'no-category',categories:undefined});
  assert.deepEqual((await call('/api/foods/'+created)).body.categories,[]);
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
  assert.deepEqual(result.body.nutrition_flags, []);
  assert.equal(result.body.weight_g, '');
  assert.equal(result.body.companions, '');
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
  // 营养标记/克重/同伴：写、清、非法值与类型
  assert.equal((await call(`/api/foods/${id}`, 'PATCH', { fields: { nutrition_flags: ['高糖', '高蛋白'], weight_g: '200', companions: '老婆、老张' } })).status, 200);
  let extended = (await call(`/api/foods/${id}`)).body;
  assert.deepEqual(extended.nutrition_flags, ['高糖', '高蛋白']);
  assert.equal(extended.weight_g, '200');
  assert.equal(extended.companions, '老婆、老张');
  assert.equal((await call(`/api/foods/${id}`, 'PATCH', { fields: { nutrition_flags: [], weight_g: '', companions: '' } })).status, 200);
  extended = (await call(`/api/foods/${id}`)).body;
  assert.deepEqual(extended.nutrition_flags, []);
  assert.equal(extended.weight_g, '');
  assert.equal(extended.companions, '');
  assert.equal((await call(`/api/foods/${id}`, 'PATCH', { fields: { nutrition_flags: ['有毒'] } })).status, 400);
  assert.equal((await call(`/api/foods/${id}`, 'PATCH', { fields: { nutrition_flags: '高糖' } })).status, 400);
  assert.equal((await call(`/api/foods/${id}`, 'PATCH', { fields: { weight_g: 200 } })).status, 400);
  assert.equal((await call('/api/foods', 'POST', food({ client_key: 'bad-flags', nutrition_flags: ['有毒'] }))).status, 400);
  const flaggedId = (await call('/api/foods', 'POST', food({ client_key: 'good-flags', nutrition_flags: ['高油'] }))).body.id;
  assert.deepEqual((await call(`/api/foods/${flaggedId}`)).body.nutrition_flags, ['高油']);
});

test('a purchase-only edit appends today without sending or overwriting form data', async () => {
  const id = await create();
  await db.query("UPDATE foods SET modify_at = $1, name = '另一台设备改名' WHERE id = $2", ['["2020-01-01"]',id]);
  const body = { fields: {}, record_purchase: true };
  assert.equal((await call('/api/foods/'+id,'PATCH',body)).status,200);
  assert.equal((await call('/api/foods/'+id,'PATCH',body)).status,200);
  const saved = (await call('/api/foods/'+id)).body;
  assert.equal(saved.name,'另一台设备改名');
  assert.equal(saved.modify_at.length,2);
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

test('foods filters search strings/objects and today; pagination keeps total on empty page', async () => {
  const id = await create();
  const old = await create({ name: '咸菜', client_key: 'other', categories: [] });
  await db.query('UPDATE foods SET modify_at = $1 WHERE id = $2', ['["2020-01-01"]', old]);
  for (const search of ['泡芙', '测试', '奶油', '鸡蛋']) {
    const result = await call(`/api/foods?search=${encodeURIComponent(search)}`);
    assert.equal(result.body.total, search === '测试' || search === '奶油' || search === '鸡蛋' ? 2 : 1);
  }
  assert.equal((await call('/api/foods?today=1')).body.total, 1);
  assert.equal((await call('/api/foods?search=鸡蛋&today=1')).body.total, 1);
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
  assert.equal((await call(`/api/foods/${id}`, 'PATCH', { fields: { companions: '老张' } })).status, 200);
  assert.equal((await call('/api/foods?search=老张')).body.total, 1);
});

test('food search ranks distinct keyword hits across fields and ingredients before pagination', async () => {
  const first = await create({ name: '抹茶泡芙', brand_name: 'ABC' });
  const second = await create({ name: '抹茶蛋糕', brand_name: 'ABC', client_key: 'cake', categories: [] });
  const third = await create({ name: '泡芙', brand_name: 'ABC', client_key: 'plain', ingredients: ['泡芙'] });
  await create({ name: '面包', brand_name: '其他', client_key: 'bread', ingredients: [] });
  const find = async (query, extra = '') => {
    const result = await call('/api/foods?search=' + encodeURIComponent(query) + extra);
    assert.equal(result.status, 200);
    return [result.body.total, result.body.items.map(row => row.id)];
  };
  assert.deepEqual(await find('  泡芙   抹茶　abc  '), [3, [first, third, second]]);
  assert.deepEqual(await find('泡芙 抹茶 抹茶'), [3, [first, third, second]]);
  assert.deepEqual(await find('鸡蛋 奶油 抹茶', '&limit=1&page=2'), [2, [first]]);
  assert.deepEqual(await find('抹茶 ABC', '&limit=1'), [3, [second]]);
  assert.deepEqual(await find('抹茶 ABC', '&limit=1&page=3'), [3, [third]]);
  assert.deepEqual(await find('抹茶 ABC', '&limit=1&page=4'), [3, []]);
  assert.deepEqual(await find('抹茶 ABC', '&today=1'), [3, [second, first, third]]);
  assert.deepEqual(await find('泡芙 蛋糕'), [3, [third, second, first]]);
  assert.deepEqual(await find('鸡蛋 泡芙 抹茶'), [3, [first, second, third]]);
  assert.deepEqual(await find('芒果 草莓'), [0, []]);
  assert.equal((await find(' 　'))[0], 4);
});

test('retired directory routes and old filter never query or create a table', async () => {
  assert.equal((await call('/api/categories')).status, 404);
  assert.equal((await call('/api/categories', 'POST', { items: [{ name: '甜品' }] })).status, 404);
  assert.equal((await call('/api/foods?category=法国')).status, 410);
  assert.equal(queries.length, 0);
  const page = (await call('/api/food-sync', 'GET', undefined, { 'X-Food-View': 'origin' })).body;
  assert.equal(page.skippedDirectory, true);
  assert.equal(page.cursor, 1);
  assert.equal(page.more, false);
  assert.equal((await db.query("SELECT to_regclass('public.categories') AS directory")).rows[0].directory, null);
});

test('retiring the populated directory preserves food data, cursors and sync triggers across cold starts', async () => {
  const id = await create({origin_country: '福建'});
  const headers = {'X-Food-View': 'origin'};
  const start = (await call('/api/food-sync', 'GET', undefined, headers)).body;
  await db.exec("CREATE TABLE categories(id serial primary key, name text UNIQUE, parentcategories text);" +
                "INSERT INTO categories(name) VALUES ('甜品');" +
                "CREATE TRIGGER food_sync_categories AFTER INSERT OR UPDATE OR DELETE ON categories FOR EACH ROW EXECUTE FUNCTION record_food_change();");
  const before = (await db.query("SELECT * FROM foods")).rows;
  await db.exec(retireDirectory);
  await db.exec(retireDirectory);
  app = await loadWorker();
  const idle = (await call(since(start), 'GET', undefined, headers)).body;
  assert.equal(idle.epoch, start.epoch);
  assert.equal(idle.cursor, start.cursor);
  assert.deepEqual(idle.items, []);
  assert.deepEqual((await db.query("SELECT * FROM foods")).rows, before);
  assert.equal((await db.query("SELECT to_regclass('public.categories') AS directory")).rows[0].directory, null);
  await call('/api/foods/' + id, 'PATCH', {fields:{origin_country:'江西'}});
  const changed = (await call(since(idle), 'GET', undefined, headers)).body;
  assert.deepEqual(changed.items.map(row => row.origin_country), ['江西']);
  assert.equal(changed.cursor, start.cursor + 1);
  assert.equal(changed.skippedDirectory, undefined);
});

test('ingredients upsert, search and pagination', async () => {
  const first = await call('/api/ingredients', 'POST', { name: ' 奶油 ' });
  assert.equal(first.status, 201);
  assert.deepEqual((await call('/api/ingredients', 'POST', { name: '奶油' })).body, first.body);
  const list = await call('/api/ingredients?search=奶&page=2&limit=1');
  assert.equal(list.body.total, 1);
  assert.deepEqual(list.body.items, []);
});

test('food and ingredient search treat percent, underscores and backslashes literally', async () => {
  await create({ name: '70%_黑巧\\A' });
  await create({ name: '70xx黑巧A', client_key: 'another' });
  for (const name of ['70%_黑巧\\A', '70xx黑巧A']) await call('/api/ingredients', 'POST', { name });
  for (const route of ['foods', 'ingredients']) {
    for (const query of ['%', '_', '\\', '70%_黑巧\\a']) {
      const result = await call('/api/' + route + '?search=' + encodeURIComponent(query));
      assert.equal(result.status, 200);
      assert.equal(result.body.total, 1, route + query);
      assert.equal(result.body.items[0].name, '70%_黑巧\\A');
    }
  }
});

test('ingredient pages use one query', async () => {
  await call('/api/ingredients', 'POST', { name: '鲜奶' });
  const start = queries.length;
  const page = await call('/api/ingredients?search=奶');
  assert.equal(queries.length - start, 1);
  assert.deepEqual(page.body.items, [{ id: 1, name: '鲜奶' }]);
});

test('invalid pagination and non-calendar dates do not reach SQL', async () => {
  for (const route of ['foods', 'ingredients']) {
    for (const params of ['page=1.5', 'limit=0.5', 'page=Infinity', 'page=999999999999999999999']) {
      assert.equal((await call('/api/' + route + '?' + params)).status, 400);
    }
  }
  for (const day of ['2026-02-29', '2026-13-01', '2026-11-31', '0000-01-01']) {
    assert.equal((await call('/api/tracks?day=' + day)).status, 400);
  }
  assert.equal(queries.length, 0);
  assert.equal((await call('/api/tracks?day=2024-02-29')).status, 200);
});

test('reject invalid weights consistently on create and edit', async () => {
  const id = await create({ weight_g: '12.5' });
  for (const weight_g of ['NaN', 'Infinity', '-2', '十克', '0x42']) {
    assert.equal((await call('/api/foods', 'POST', food({ weight_g }))).status, 400);
    assert.equal((await call('/api/foods/' + id, 'PATCH', { fields: { weight_g } })).status, 400);
  }
  assert.equal((await call('/api/foods/' + id)).body.weight_g, '12.5');
});

test('bootstrap coalesces concurrent requests and does not migrate existing data', async () => {
  const results = await Promise.all([call('/api/food-sync'), call('/api/ingredients'), call('/api/tracks/days')]);
  assert.ok(results.every(result => result.status === 200), JSON.stringify(errors));
  assert.equal(queries.filter(query => query.startsWith('DO $schema$')).length, 1);
  const schema = queries.find(query => query.startsWith('DO $schema$'));
  assert.match(schema, /ALTER TABLE foods ADD COLUMN IF NOT EXISTS freshness/);
  assert.match(schema, /ALTER TABLE foods ADD COLUMN IF NOT EXISTS origin_country/);
  assert.match(schema, /ALTER TABLE foods ADD COLUMN IF NOT EXISTS manufacturer/);
  assert.match(schema, /ALTER TABLE foods ADD COLUMN IF NOT EXISTS nutrition_flags/);
  assert.match(schema, /ALTER TABLE foods ADD COLUMN IF NOT EXISTS weight_g/);
  assert.match(schema, /ALTER TABLE foods ADD COLUMN IF NOT EXISTS companions/);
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
  assert.equal((await db.query("SELECT to_regclass('public.categories') AS directory")).rows[0].directory, null);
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
  for (const path of ['/api/foods', '/api/ingredients', '/api/quotes', '/api/tracks']) {
    assert.equal((await call(path, 'POST', null)).status, 400, path);
  }
});

test('journal atlas pages preserve precise, nearby, same-time and late points across all dates', async () => {
  const journal = { 'X-Owner-App': 'journal', Authorization: journalSession };
  const path = '/api/tracks/atlas';
  const get = (query = '') => call(path + query, 'GET', undefined, journal);
  assert.equal((await call(path)).status, 403);
  assert.equal((await call(path, 'GET', undefined, { ...journal, Authorization: '' })).status, 401);
  for (const query of ['?after=-1', '?after=bad', '?limit=0', '?limit=10001']) {
    assert.equal((await get(query)).status, 400);
  }
  const points = Array.from({ length: 65 }, (_, i) => ({
    ts: 1700000000000 + Math.max(0, i - 1) * 86400000, lat: 31.12345678 + i / 1e7, lng: 121.34567891
  }));
  points.push({ ...points[0], ts: 1500000000000 });
  assert.equal((await call('/api/tracks', 'POST', { points }, journal)).body.inserted, points.length);
  const first = (await get('?limit=33')).body;
  assert.equal(first.hasMore, true);
  const second = (await get('?after=' + first.points.at(-1)[0] + '&limit=33')).body;
  assert.equal(second.hasMore, false);
  assert.deepEqual([...first.points, ...second.points].map(row => row.slice(1)),
    points.map(p => [p.ts, p.lat, p.lng]));
  assert.deepEqual((await get('?after=' + second.points.at(-1)[0])).body, { points: [], hasMore: false });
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
  for (const bad of [{ lat: null }, { lng: false }, { ts: " " }]) {
    assert.equal((await call('/api/tracks', 'POST', { points: [{ ...points[0], ...bad }] })).status, 400);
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
  const response = await app.fetch(new Request('https://test.invalid/api/upload', { method: 'POST', headers: { Authorization: fakeSession }, body: form }), env);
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

test('journal signs only immutable journal paths and keeps publisher and owner access separate', async () => {
  const file = 'f'.repeat(64) + '.mp4';
  const path = '/api/journal/media/' + file;
  const journal = { 'X-Owner-App': 'journal', Authorization: journalSession };
  assert.equal((await call(path)).status, 403);
  assert.equal((await call(path, 'GET', undefined, { ...journal, Authorization: '' })).status, 401);
  assert.equal((await call(path, 'POST', {}, journal)).status, 403);
  assert.equal((await call(path, 'DELETE', undefined, journal)).status, 405);
  const get = await call(path, 'GET', undefined, journal);
  assert.equal(get.status, 200);
  assert.equal(get.headers.get('cache-control'), 'no-store');
  assert.equal(new URL(get.body.url).pathname, '/journal/' + file);
  assert.equal(get.body.upload, undefined);
  const [start, end] = verifyCosSignature(get.body.url, 'get');
  assert.equal(end - start, 900);
  const publisher = { Authorization: 'Bearer publisher-token' };
  env.JOURNAL_PUBLISH_TOKEN = 'publisher-token';
  try {
    assert.equal((await call(path, 'POST', {}, journal)).status, 403);
    for (const name of ['photo.jpg', 'myfood%2f' + file, file + '.js']) {
      assert.equal((await call('/api/journal/media/' + name, 'POST', {}, publisher)).status, 400);
    }
    const put = await call(path, 'POST', {}, publisher);
    assert.equal(put.status, 200);
    assert.equal(new URL(put.body.upload).pathname, '/journal/' + file);
    verifyCosSignature(put.body.upload, 'put');
    verifyCosSignature(put.body.url, 'get');
    assert.equal(queries.length, 0);
  } finally { delete env.JOURNAL_PUBLISH_TOKEN; }
});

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

test('owner login guards all personal data before accessing the database or storage', async () => {
  for (const [path, method] of [
    ['/api/foods', 'GET'], ['/api/foods/1', 'DELETE'], ['/api/foods/1', 'PATCH'],
    ['/api/categories', 'GET'], ['/api/ingredients', 'POST'], ['/api/upload', 'POST'],
    ['/api/quotes', 'GET'], ['/api/stats', 'GET'], ['/api/tracks', 'POST'], ['/api/tracks/days', 'GET']
  ]) {
    for (const Authorization of ['', 'Bearer invalid', journalSession]) {
      assert.equal((await call(path, method, undefined, { Authorization })).status, 401);
    }
  }
  assert.equal(queries.length, 0);
  assert.equal(requests.length, 0);
  assert.equal((await call('/api/config', 'GET', undefined, { Authorization: '' })).status, 200);
  const journal = { 'X-Owner-App': 'journal', Authorization: journalSession };
  assert.equal((await call('/api/foods', 'GET', undefined, journal)).status, 403);
  assert.equal((await call('/api/tracks/days', 'GET', undefined, journal)).status, 200);
  assert.equal((await call('/api/tracks/days', 'GET', undefined, { ...journal, Authorization: fakeSession })).status, 401);
  for (const path of ['/auth/send', '/auth/verify', '/auth/logout']) {
    const res = await call(path, 'POST', {}, {Authorization: ''});
    assert.deepEqual(res.body, {forwarded: path, name: 'myfood/v1/food'});
    assert.equal((await call(path, 'POST', {}, journal)).body.name, 'myfood/v1/journal');
    assert.equal((await call(path)).status, 405);
  }
  const req = new Request('https://test.invalid/api/foods', {headers: {Authorization: fakeSession}});
  assert.equal((await app.fetch(req, {...env, OWNER_LOGIN: undefined})).status, 503);
});
