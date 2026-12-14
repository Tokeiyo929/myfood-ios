// MyFood Cloudflare Worker - API gateway
import { neon } from "@neondatabase/serverless";

const CONFIG = {
  pagination: { page_size: 10, ingredient_page_size: 200, max_page_size: 50, scroll_threshold: 160 },
  image: { max_dimension: 640, quality: 0.5, signed_url_expiry: 604800, upload_signed_url_expiry: 3600, upload_timeout: 90000, client_upload_timeout: 100000, max_upload_bytes: 20 * 1024 * 1024 },
  storage: { prefix: "myfood/", page_size: 1000, signature_expiry: 600, count_cache_ms: 10 * 60 * 1000 },
  tracking: { max_points: 500, days_limit: 60 },
  monitor: { host: "monitor.tencentcloudapi.com", service: "monitor", region: "ap-guangzhou", version: "2018-07-24", namespace: "QCE/COS", metric: "InternetTraffic", period: 86400, window: 86400, timeout: 10000 },
  flavor_scale: { default_level: 50, min_level: 0, max_level: 100, low_threshold: 25, mid_threshold: 50, high_threshold: 75 },
  preferences: {
    excellent: { value: "推荐吃", label: "推荐吃", level: 100, face: "😄" },
    good: { value: "偏好吃", label: "偏好吃", level: 50, face: "🙂" },
    bad: { value: "偏难吃", label: "偏难吃", level: 0, face: "😞" },
  },
  flavors: ["酸", "甜", "苦", "辣", "咸"],
  // 货架新鲜度分类，单选、可清空（空串表示未选择）
  freshness: ["日清", "短保", "冻转鲜", "长保"],
  // 营养标记，多选（高糖/高油为不利标记，高蛋白为有利标记）
  nutritionFlags: ["高糖", "高油", "高蛋白"],
};

const PREFERENCE_VALUES = new Set(Object.values(CONFIG.preferences).map(item => item.value));
const FRESHNESS_VALUES = new Set([...CONFIG.freshness, ""]);
const NUTRITION_FLAGS = new Set(CONFIG.nutritionFlags);
const EXIF_LIMITS = { ifdEntries: 64, gpsEntries: 32, asciiLength: 256 };
const CORS_HEADERS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Methods": "GET, POST, PATCH, DELETE, OPTIONS",
  "Access-Control-Allow-Headers": "Content-Type, X-Cleanup-Token",
};

function calcGps(dv, base, gpsPtr, little) {
  try {
    const gp = gpsPtr;
    if (gp < base || gp + 2 > dv.byteLength) return null;
    const gc = Math.min(dv.getUint16(gp, little), EXIF_LIMITS.gpsEntries, Math.floor((dv.byteLength - gp - 2) / 12));
    let lat = null, lng = null, latRef = null, lngRef = null;
    for (let i = 0; i < gc; i++) {
      const en = gp + 2 + i * 12;
      const tag = dv.getUint16(en, little);
      const type = dv.getUint16(en + 2, little);
      const cnt = dv.getUint32(en + 4, little);
      if (cnt < 1) continue;
      if ((tag === 1 || tag === 3) && type === 2) {
        if (cnt > 4 || en + 9 > dv.byteLength) continue;
        const s = en + 8;
        const ref = String.fromCharCode(dv.getUint8(s));
        if (tag === 1) latRef = ref;
        else lngRef = ref;
        continue;
      }
      if ((tag !== 2 && tag !== 4) || type !== 5 || cnt < 3) continue;
      const s = base + dv.getUint32(en + 8, little);
      if (s < base || s + cnt * 8 > dv.byteLength) continue;
      const rat = function (idx) {
        const p = s + idx * 8;
        if (p < base || p + 8 > dv.byteLength) return null;
        const den = dv.getUint32(p + 4, little);
        return den ? dv.getUint32(p, little) / den : null;
      };
      const degrees = rat(0), minutes = rat(1), seconds = rat(2);
      if (degrees == null || minutes == null || seconds == null) continue;
      const value = degrees + minutes / 60 + seconds / 3600;
      if (tag === 2) lat = value;
      else lng = value;
    }
    if (lat == null || lng == null) return null;
    if (latRef === "S") lat = -lat;
    if (lngRef === "W") lng = -lng;
    return { latitude: lat, longitude: lng };
  } catch (e) { return null; }
}
function parseHeicExif(buf) {
  const a = new Uint8Array(buf);
  // 搜索 Exif\x00\x00 后跟 II/MM 的 TIFF 头
  for (let i = 0; i + 14 <= a.length; i++) {
    if (a[i] === 0x45 && a[i+1] === 0x78 && a[i+2] === 0x69 && a[i+3] === 0x66 && a[i+4] === 0x00 && a[i+5] === 0x00 && ((a[i+6] === 0x49 && a[i+7] === 0x49) || (a[i+6] === 0x4d && a[i+7] === 0x4d))) { return parseTiff(new DataView(buf), i + 6); }
  }
  return {};
}
function parseMeta(buf) {
  const b = new Uint8Array(buf);
  if (buf.byteLength >= 12 && String.fromCharCode(b[4], b[5], b[6], b[7]) === "ftyp") {
    const brand = String.fromCharCode(b[8], b[9], b[10], b[11]);
    if (brand === "heic" || brand === "heix" || brand === "hevc" || brand === "mif1" || brand === "avif") return parseHeicExif(buf);
  }
  return parseJpegExif(buf);
}
function parseJpegExif(buf) {
  try {
    const dv = new DataView(buf);
    let off = 0; const attr = new Uint8Array(buf);
    if (attr[0] !== 0xFF || attr[1] !== 0xD8) return {};
    off = 2;
    while (off + 4 < buf.byteLength) {
      if (attr[off] !== 0xFF) { off++; continue; }
      const marker = attr[off + 1];
      if (marker === 0xDA || marker === 0xD9) break;
      const len = dv.getUint16(off + 2);
      if (len < 2 || off + 2 + len > buf.byteLength) return {};
      if (marker === 0xE1) {
        if (attr[off + 4] === 0x45 && attr[off + 5] === 0x78 && attr[off + 6] === 0x69 && attr[off + 7] === 0x66) {
          return parseTiff(dv, off + 10);
        }
      }
      off += 2 + len;
    }
  } catch (e) {}
  return {};
}
function readAscii(dv, entry, base, little) {
  const count = dv.getUint32(entry + 4, little);
  if (!count || count > EXIF_LIMITS.asciiLength) return "";
  const offset = count <= 4 ? entry + 8 : base + dv.getUint32(entry + 8, little);
  if (offset < base || offset + count > dv.byteLength) return "";
  let value = "";
  for (let i = 0; i < count - 1; i++) value += String.fromCharCode(dv.getUint8(offset + i));
  return value;
}

function readIfd(dv, base, ptr, little) {
  if (ptr < base || ptr + 2 > dv.byteLength) return {};
  const count = Math.min(dv.getUint16(ptr, little), EXIF_LIMITS.ifdEntries, Math.floor((dv.byteLength - ptr - 2) / 12));
  let exifPtr = null, gpsPtr = null, takenAt = "";
  for (let i = 0; i < count; i++) {
    const entry = ptr + 2 + i * 12;
    const tag = dv.getUint16(entry, little);
    const type = dv.getUint16(entry + 2, little);
    if (tag === 0x8769 && type === 4) exifPtr = base + dv.getUint32(entry + 8, little);
    if (tag === 0x8825 && type === 4) gpsPtr = base + dv.getUint32(entry + 8, little);
    if (tag === 0x9003 && type === 2 && !takenAt) takenAt = readAscii(dv, entry, base, little);
  }
  return { exifPtr, gpsPtr, takenAt };
}

function parseTiff(dv, base) {
  try {
    if (base < 0 || base + 8 > dv.byteLength) return {};
    const little = dv.getUint16(base) === 0x4949;
    if (!little && dv.getUint16(base) !== 0x4D4D) return {};
    const ifd0 = dv.getUint32(base + 4, little);
    const root = readIfd(dv, base, base + ifd0, little);
    const exif = root.exifPtr ? readIfd(dv, base, root.exifPtr, little) : {};
    const takenAt = root.takenAt || exif.takenAt;
    const gps = root.gpsPtr ? calcGps(dv, base, root.gpsPtr, little) : null;
    const result = {};
    if (takenAt) result.taken_at = takenAt;
    if (gps) Object.assign(result, gps);
    return result;
  } catch (e) {}
  return {};
}
const json = (v, status = 200) => new Response(JSON.stringify(v), {
  status,
  headers: { "Content-Type": "application/json; charset=utf-8", "Cache-Control": "no-store", ...CORS_HEADERS },
});

// 轨迹按日查询的时区分钟偏移（±14h 界内），非法/缺省按 0（UTC）
const clampTz = (raw) => {
  const n = Number(raw ?? 0);
  if (!Number.isFinite(n)) return 0;
  return Math.max(-840, Math.min(840, Math.round(n)));
};

async function cosSignedUrl(env, key) {
  const { host, authorization } = await cosAuthorization(env, "get", "/" + key, CONFIG.image.signed_url_expiry);
  return `https://${host}/${encodeURI(key)}?${authorization}`;
}

async function cosAuthorization(env, method, path, expiry) {
  const { secretId, secretKey, host } = cosConfig(env);
  const formatStr = `${method}\n${path}\n\nhost=${host}\n`;
  const sha1Hex = await sha1HexStr(formatStr);
  const now = Math.floor(Date.now() / 1000) - 60;
  const end = now + expiry;
  const signTime = `${now};${end}`;
  const strToSign = `sha1\n${signTime}\n${sha1Hex}\n`;
  const signKey = await hmacSha1(signTime, secretKey);
  const signature = await hmacSha1(strToSign, signKey);
  const authorization = `q-sign-algorithm=sha1&q-ak=${secretId}&q-sign-time=${signTime}&q-key-time=${signTime}&q-header-list=host&q-url-param-list=&q-signature=${signature}`;
  return { host, authorization };
}

async function sha1HexStr(data) {
  const buf = await crypto.subtle.digest("SHA-1", new TextEncoder().encode(data));
  return hex(new Uint8Array(buf));
}

async function hmacSha1(data, key) {
  const enc = new TextEncoder();
  const cryptoKey = await crypto.subtle.importKey("raw", enc.encode(key), { name: "HMAC", hash: "SHA-1" }, false, ["sign"]);
  const sig = await crypto.subtle.sign("HMAC", cryptoKey, enc.encode(data));
  return hex(new Uint8Array(sig));
}
async function sha256Hex(data) {
  const buf = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(data));
  return hex(new Uint8Array(buf));
}
function hex(buf) { return [...buf].map(b => b.toString(16).padStart(2, "0")).join(""); }

async function listCosKeys(env) {
  const { host } = cosConfig(env);
  const keys = [];
  let marker = "";
  while (true) {
    const q = await cosListQuery(env, marker);
    const res = await fetch(`https://${host}/?${q}`, { headers: { "User-Agent": "myfood-worker" } });
    if (!res.ok) throw new Error("COS list " + res.status);
    const text = await res.text();
    const keyRe = /<Key>([^<]+)<\/Key>/g;
    let match, last = null;
    while ((match = keyRe.exec(text))) { keys.push(match[1]); last = match[1]; }
    if (!/<IsTruncated>true<\/IsTruncated>/.test(text)) return keys;
    if (!last || last === marker) throw new Error("COS list pagination stalled");
    marker = last;
  }
}

async function runCosCleanup(env) {
  const sql = neon(env.DATABASE_URL);
  await ensureSchema(sql);
  const stats = await sql`SELECT image_path FROM foods WHERE image_path <> ''`;
  const referenced = new Set(stats.map(r => r.image_path).filter(key => key.startsWith(CONFIG.storage.prefix)));
  const keys = await listCosKeys(env);
  const orphans = keys.filter(k => !referenced.has(k));
  const deleted = [];
  const failed = [];
  for (const key of orphans) {
    try {
      if (await cosDeleteObject(env, key)) deleted.push(key);
      else failed.push(key);
    } catch (error) {
      failed.push(key);
    }
  }
  return { cos: keys.length, db: referenced.size, orphan: orphans.length, deleted, failed };
}

async function cosDeleteObject(env, key) {
  if (!key.startsWith(CONFIG.storage.prefix)) return false;
  const { host, authorization } = await cosAuthorization(env, "delete", "/" + key, CONFIG.storage.signature_expiry);
  const res = await fetch(`https://${host}/${encodeURI(key)}?${authorization}`, { method: "DELETE", headers: { "User-Agent": "myfood-worker" } });
  return res.ok;
}
let cosObjectsCache = null;
async function cosListQuery(env, marker) {
  const { authorization } = await cosAuthorization(env, "get", "/", CONFIG.storage.signature_expiry);
  const params = new URLSearchParams(authorization);
  params.set("max-keys", String(CONFIG.storage.page_size));
  params.set("prefix", CONFIG.storage.prefix);
  if (marker) params.set("marker", marker);
  return params.toString();
}
async function cachedCosKeys(env) {
  const { host } = cosConfig(env);
  const now = Date.now();
  if (cosObjectsCache && cosObjectsCache.host === host && now - cosObjectsCache.ts < CONFIG.storage.count_cache_ms) return cosObjectsCache.keys;
  const keys = await listCosKeys(env);
  cosObjectsCache = { host, ts: now, keys };
  return keys;
}
function cosConfig(env) {
  const { COS_SECRET_ID: secretId, COS_SECRET_KEY: secretKey, COS_BUCKET: bucket, COS_REGION: region } = env;
  if (![secretId, secretKey, bucket, region].every(value => typeof value === "string" && value)) {
    throw new Error("COS configuration missing");
  }
  return { secretId, secretKey, host: `${bucket}.cos.${region}.myqcloud.com` };
}
async function hmacSha256Raw(data, keyBytes) {
  const enc = new TextEncoder();
  const cryptoKey = await crypto.subtle.importKey("raw", keyBytes, { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const sig = await crypto.subtle.sign("HMAC", cryptoKey, enc.encode(data));
  return new Uint8Array(sig);
}

async function qcloudGetMonitor(env, body) {
  const { secretId, secretKey } = cosConfig(env);
  const { host, service, region, version, timeout } = CONFIG.monitor;
  const timestamp = Math.floor(Date.now() / 1000);
  const date = new Date(timestamp * 1000).toISOString().slice(0, 10);
  const payload = JSON.stringify(body);
  const hashedPayload = await sha256HexStr(payload);
  const canonicalHeaders = `content-type:application/json; charset=utf-8
host:${host}
`;
  const signedHeaders = "content-type;host";
  const canonicalRequest = `POST
/

${canonicalHeaders}
${signedHeaders}
${hashedPayload}`;
  const scope = `${date}/${service}/tc3_request`;
  const hc = await sha256HexStr(canonicalRequest);
  const stringToSign = `TC3-HMAC-SHA256
${timestamp}
${scope}
${hc}`;
  const enc = new TextEncoder();
  const kd = await hmacSha256Raw(date, enc.encode("TC3" + secretKey));
  const ks = await hmacSha256Raw(service, kd);
  const kg = await hmacSha256Raw("tc3_request", ks);
  const sigB = await hmacSha256Raw(stringToSign, kg);
  const signature = hex(sigB);
  const authorization = `TC3-HMAC-SHA256 Credential=${secretId}/${scope}, SignedHeaders=${signedHeaders}, Signature=${signature}`;
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeout);
  try {
    const response = await fetch(`https://${host}`, { method: "POST", headers: { "Content-Type": "application/json; charset=utf-8", Host: host, "X-TC-Action": "GetMonitorData", "X-TC-Version": version, "X-TC-Timestamp": String(timestamp), "X-TC-Region": region, "X-TC-Service": service, Authorization: authorization }, body: payload, signal: controller.signal });
    if (!response.ok) throw new Error(`Tencent monitor failed: ${response.status}`);
    return await response.json();
  } catch (e) {
    if (e.name === "AbortError") throw new Error("Tencent monitor timeout");
    throw e;
  } finally {
    clearTimeout(timer);
  }
}

async function sha256HexStr(data) {
  const buf = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(data));
  return hex(new Uint8Array(buf));
}

async function cosPut(env, key, body, contentType) {
  const { host, authorization } = await cosAuthorization(env, "put", "/" + key, CONFIG.image.upload_signed_url_expiry);
  const url = `https://${host}/${encodeURI(key)}`;
  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), CONFIG.image.upload_timeout);
  try {
    const response = await fetch(url, { method: "PUT", headers: { Authorization: authorization, "Content-Type": contentType }, body, signal: controller.signal });
    if (!response.ok) throw new Error(`COS upload failed: ${response.status}`);
  } catch (e) {
    if (e.name === "AbortError") throw new Error("COS upload timeout");
    throw e;
  } finally {
    clearTimeout(timeout);
  }
}

async function foodFromRow(env, r) {
  const modifyAt = JSON.parse(r.modify_at);
  const [original = null, discount = null] = r.price ?? [];
  return {
    ...r,
    price: original === null && discount === null ? null : [original, discount],
    ingredients: JSON.parse(r.ingredients),
    flavors: JSON.parse(r.flavors),
    categories: JSON.parse(r.categories),
    nutrition_flags: JSON.parse(r.nutrition_flags),
    image_path: r.image_path ? await cosSignedUrl(env, r.image_path) : "",
    image_metadata: JSON.parse(r.image_metadata),
    category_rank: JSON.parse(r.category_rank),
    modify_at: modifyAt,
    comment: JSON.parse(r.comment),
    repurchase: Math.max(0, modifyAt.length - 1),
  };
}

function normalizePrice(value) {
  if (value == null || value === "") return null;
  const price = Array.isArray(value) ? value : [value];
  if (!price.length) return null;
  if (price.length > 2 || price.some(part => part != null && part !== "" && !["number", "string"].includes(typeof part))) return undefined;
  const [original, discount] = [price[0], price[1]].map(part => part == null || part === "" ? null : Number(part));
  if ([original, discount].some(part => part !== null && (!Number.isFinite(part) || part < 0))) return undefined;
  if (original === null && discount === null) return null;
  return JSON.stringify([original, discount]);
}

function worthItValue(value) {
  return value === true ? "yes" : value === false ? "no" : "";
}

let schemaPromise;

// B 站交互全部由 App 直连:Cloudflare 出口 IP 被 B 站数据面按 IP 门禁拒绝
// (HTTP 412,与 UA 无关——自定义 UA 与浏览器 UA 都实验过;nav/view/search/
// playurl 四点全挂,playurl 于 2026-12-04 起也纳入门禁)。App 设备家宽 IP
// 可过 search(wbi 签名+自造 buvid)/pagelist/playurl 匿名链路;view 端点对
// 匿名也 412,由同族的 player/pagelist 替代。worker 的 music 面只剩曲库与
// 播放计数。

// 最新发版(供设置页检查更新):tag 形如 ipa-<run号>;GitHub API 结果缓存 10 分钟。
// 匿名 GitHub API 限额 60 次/时且按 IP 计——Cloudflare 出口 IP 全平台共享,必然 403,
// 所以必须带 GITHUB_TOKEN(secret);拉取失败时回退旧缓存,不让设置页整卡报错。
let releaseCache = { at: 0, data: null };
async function latestRelease(env) {
  const now = Date.now();
  if (releaseCache.data && now - releaseCache.at < 10 * 60 * 1000) return releaseCache.data;
  try {
    const headers = { "User-Agent": "myfood-worker" };
    if (env.GITHUB_TOKEN) headers.Authorization = `Bearer ${env.GITHUB_TOKEN}`;
    const res = await fetch("https://api.github.com/repos/Tokeiyo929/myfood-ios/releases/latest", { headers });
    if (!res.ok) throw new Error(`github ${res.status}`);
    const r = await res.json();
    const m = /^ipa-(\d+)$/.exec(r.tag_name || "");
    const data = { build: m ? Number(m[1]) : 0, tag: r.tag_name || "" };
    releaseCache = { at: now, data };
    return data;
  } catch (e) {
    if (releaseCache.data) return releaseCache.data; // 拉新失败时旧数据也比报错强
    throw e;
  }
}

async function initSchema(sql) {
  // One round trip to initialize a fresh database; legacy upgrades live in migrations/.
  await sql`DO $schema$ BEGIN
    CREATE TABLE IF NOT EXISTS foods (id SERIAL PRIMARY KEY, name VARCHAR(255) NOT NULL, brand_name VARCHAR(255) NOT NULL DEFAULT '', price JSONB, categories TEXT NOT NULL DEFAULT '[]', ingredients TEXT NOT NULL, flavors TEXT NOT NULL, preference VARCHAR(32) NOT NULL, modify_at TEXT NOT NULL DEFAULT '[]', image_path VARCHAR(500) NOT NULL DEFAULT '', image_metadata TEXT NOT NULL DEFAULT '{}', client_key VARCHAR(64) NOT NULL DEFAULT '', comment TEXT NOT NULL DEFAULT '[]', worth_it VARCHAR(4) NOT NULL DEFAULT '', freshness VARCHAR(8) NOT NULL DEFAULT '', category_rank TEXT NOT NULL DEFAULT '{}', origin_country VARCHAR(255) NOT NULL DEFAULT '', manufacturer VARCHAR(255) NOT NULL DEFAULT '', nutrition_flags TEXT NOT NULL DEFAULT '[]', weight_g VARCHAR(32) NOT NULL DEFAULT '', companions VARCHAR(255) NOT NULL DEFAULT '');
    ALTER TABLE foods ADD COLUMN IF NOT EXISTS freshness VARCHAR(8) NOT NULL DEFAULT '';
    ALTER TABLE foods ADD COLUMN IF NOT EXISTS origin_country VARCHAR(255) NOT NULL DEFAULT '';
    ALTER TABLE foods ADD COLUMN IF NOT EXISTS manufacturer VARCHAR(255) NOT NULL DEFAULT '';
    ALTER TABLE foods ADD COLUMN IF NOT EXISTS nutrition_flags TEXT NOT NULL DEFAULT '[]';
    ALTER TABLE foods ADD COLUMN IF NOT EXISTS weight_g VARCHAR(32) NOT NULL DEFAULT '';
    ALTER TABLE foods ADD COLUMN IF NOT EXISTS companions VARCHAR(255) NOT NULL DEFAULT '';
    CREATE UNIQUE INDEX IF NOT EXISTS foods_client_key_unique ON foods (client_key) WHERE client_key <> '';
    CREATE TABLE IF NOT EXISTS categories (id SERIAL PRIMARY KEY, name VARCHAR(255) UNIQUE NOT NULL, parentcategories VARCHAR(255) NOT NULL DEFAULT '');
    CREATE TABLE IF NOT EXISTS ingredients (id SERIAL PRIMARY KEY, name VARCHAR(255) UNIQUE NOT NULL);
    CREATE TABLE IF NOT EXISTS quotes (id SERIAL PRIMARY KEY, text TEXT NOT NULL, note TEXT NOT NULL DEFAULT '', client_key VARCHAR(64) NOT NULL DEFAULT '', created_at TIMESTAMPTZ NOT NULL DEFAULT now());
    CREATE UNIQUE INDEX IF NOT EXISTS quotes_client_key_unique ON quotes (client_key) WHERE client_key <> '';
    CREATE TABLE IF NOT EXISTS track_points (id BIGSERIAL PRIMARY KEY, lat DOUBLE PRECISION NOT NULL, lng DOUBLE PRECISION NOT NULL, accuracy DOUBLE PRECISION, recorded_at TIMESTAMPTZ NOT NULL DEFAULT now(), altitude DOUBLE PRECISION, speed DOUBLE PRECISION, heading DOUBLE PRECISION);
    CREATE INDEX IF NOT EXISTS track_points_day_idx ON track_points (recorded_at);
    ALTER TABLE track_points ADD COLUMN IF NOT EXISTS altitude DOUBLE PRECISION;
    ALTER TABLE track_points ADD COLUMN IF NOT EXISTS speed DOUBLE PRECISION;
    ALTER TABLE track_points ADD COLUMN IF NOT EXISTS heading DOUBLE PRECISION;
    CREATE TABLE IF NOT EXISTS playlist_backups (token_hash TEXT PRIMARY KEY, payload TEXT NOT NULL, size INTEGER NOT NULL, lists INTEGER NOT NULL, tracks INTEGER NOT NULL, updated_at TIMESTAMPTZ NOT NULL DEFAULT now());
    CREATE TABLE IF NOT EXISTS music_play_counts (
      video_id TEXT PRIMARY KEY CHECK (video_id ~ '^BV[0-9A-Za-z]{10}$'),
      play_count BIGINT NOT NULL CHECK (play_count > 0)
    );
  END $schema$`;
}

// shortcut: one bootstrap per isolate; move it to deployment when schema changes become frequent.
function ensureSchema(sql) {
  if (!schemaPromise) schemaPromise = initSchema(sql).catch(error => { schemaPromise = null; throw error; });
  return schemaPromise;
}

export default {
  async scheduled(controller, env, ctx) {
    const r = await runCosCleanup(env);
    console.log('[cos-orphan-clean] cos=' + r.cos + ' db=' + r.db + ' orphan=' + r.orphan + ' deleted=' + r.deleted.length + ' failed=' + r.failed.length);
  },
  async fetch(request, env) {
    const url = new URL(request.url);
    const path = url.pathname;

    try {
      if (request.method === "OPTIONS") return new Response(null, { status: 204, headers: CORS_HEADERS });
      if (path === "/api/config") {
        return json({ pagination: CONFIG.pagination, image: CONFIG.image, tracking: CONFIG.tracking, flavor_scale: CONFIG.flavor_scale, preferences: CONFIG.preferences, flavors: CONFIG.flavors, freshness: CONFIG.freshness, nutritionFlags: CONFIG.nutritionFlags });
      }
      if (path === "/api/version") {
        return json(await latestRelease(env));
      }
      // Older app builds can launch with their cached library and clear their old reporting queue.
      if (path === "/api/music/tracks" && request.method === "GET") return json({ items: [], total: 0 });
      if (path === "/api/music/plays" && request.method === "POST") return json({ retired: true });

      if (typeof env.DATABASE_URL !== "string" || !env.DATABASE_URL) throw new Error("DATABASE_URL missing");
      const sql = neon(env.DATABASE_URL);
      // 播放次数回读（闭环另一半）：POST 上报走单调 max upsert，GET 取回
      // 跨设备合并后的聚合，供重装/新机把计数拉回本地。同一 token 门禁；
      // int8 以 int 输出（本地计数本来就是 Int，字面量直接可用）。
      if (path === "/api/music/device-plays" && request.method === "GET") {
        const token = (env.PLAYLIST_BACKUP_TOKEN || "").trim();
        const presented = (request.headers.get("x-backup-token") || "").trim();
        if (!token || token !== presented) return json({ error: "unauthorized" }, 401);
        await ensureSchema(sql);
        const rows = await sql`SELECT video_id, play_count::int AS play_count FROM music_play_counts ORDER BY video_id`;
        return json({ items: rows });
      }
      if (path === "/api/music/device-plays" && request.method === "POST") {
        const token = (env.PLAYLIST_BACKUP_TOKEN || "").trim();
        const presented = (request.headers.get("x-backup-token") || "").trim();
        if (!token || token !== presented) return json({ error: "unauthorized" }, 401);
        const body = await request.json().catch(() => null);
        if (!Array.isArray(body?.items) || !body.items.length || body.items.length > 200) {
          return json({ error: "expected 1 to 200 play counts" }, 400);
        }

        const counts = new Map();
        for (const item of body.items) {
          if (typeof item?.video_id !== "string" || !/^BV[0-9A-Za-z]{10}$/.test(item.video_id)
              || !Number.isSafeInteger(item.play_count) || item.play_count < 1) {
            return json({ error: "invalid play count" }, 400);
          }
          counts.set(item.video_id, Math.max(counts.get(item.video_id) ?? 0, item.play_count));
        }
        const items = Array.from(counts, ([video_id, play_count]) => ({ video_id, play_count }));
        await ensureSchema(sql);
        await sql`INSERT INTO music_play_counts (video_id, play_count)
          SELECT video_id, play_count
          FROM jsonb_to_recordset(${JSON.stringify(items)}::jsonb) AS incoming(video_id TEXT, play_count BIGINT)
          ON CONFLICT (video_id) DO UPDATE SET play_count = EXCLUDED.play_count
          WHERE music_play_counts.play_count < EXCLUDED.play_count`;
        return json({ synced: items.length });
      }
      // 歌单云备份 (换机往返的云端一半): App 把 exportJSON 的原文整包
      // 上传, GET 取回同一原文。鉴权用 x-backup-token 头对比
      // PLAYLIST_BACKUP_TOKEN secret; 库里只存 token 的 sha256, 不落明文。
      // 单槽 upsert (一台口令一份最新备份), 上传体上限 256KB —— 歌单文本
      // 再大也到不了, 纯防滥用。列表/曲目计数在服务端解析原文统计, 拒收
      // 非法备份体。
      if (path === "/api/music/playlists/backup") {
        await ensureSchema(sql);
        const token = (env.PLAYLIST_BACKUP_TOKEN || "").trim();
        const presented = (request.headers.get("x-backup-token") || "").trim();
        if (!token || !presented || presented !== token) return json({ error: "unauthorized" }, 401);
        const tokenHash = await sha256Hex(presented);
        if (request.method === "POST") {
          const body = await request.json().catch(() => null);
          const payload = typeof body?.payload === "string" ? body.payload : "";
          if (!payload) return json({ error: "payload missing" }, 400);
          if (payload.length > 256 * 1024) return json({ error: "payload too large" }, 413);
          let parsed;
          try { parsed = JSON.parse(payload); } catch { return json({ error: "payload not json" }, 400); }
          if (!parsed || parsed.version !== 1 || !Array.isArray(parsed.playlists)) return json({ error: "payload not a backup" }, 400);
          let lists = 0, tracks = 0;
          for (const entry of parsed.playlists) {
            const bvids = Array.isArray(entry?.bvids) ? entry.bvids.filter(b => typeof b === "string" && b) : [];
            const name = typeof entry?.name === "string" ? entry.name.trim() : "";
            if (!name || !bvids.length) continue;
            lists += 1;
            tracks += bvids.length;
          }
          if (!lists) return json({ error: "payload has no lists" }, 400);
          const rows = await sql`INSERT INTO playlist_backups (token_hash, payload, size, lists, tracks, updated_at) VALUES (${tokenHash}, ${payload}, ${payload.length}, ${lists}, ${tracks}, now()) ON CONFLICT (token_hash) DO UPDATE SET payload = EXCLUDED.payload, size = EXCLUDED.size, lists = EXCLUDED.lists, tracks = EXCLUDED.tracks, updated_at = now() RETURNING updated_at`;
          return json({ size: payload.length, lists, tracks, updated_at: rows[0]?.updated_at ?? null });
        }
        if (request.method === "GET") {
          const rows = await sql`SELECT payload, size, lists, tracks, updated_at FROM playlist_backups WHERE token_hash = ${tokenHash}`;
          if (!rows.length) return json({ error: "no backup yet" }, 404);
          return json(rows[0]);
        }
        return json({ error: "method not allowed" }, 405);
      }
      if (path === "/api/stats") {
        await ensureSchema(sql);
        const stats = await sql`SELECT count(*) AS n, count(*) FILTER (WHERE image_path <> '') AS photos, array_agg(image_path) FILTER (WHERE image_path <> '') AS image_paths, MIN(NULLIF(modify_at::jsonb ->> 0, '')) AS start_date FROM foods`;
        const totalN = Number(stats[0].n);
        const photosN = Number(stats[0].photos);
        let traffic = null, monitorError = null;
        try {
          const now = Math.floor(Date.now() / 1000);
          const begin = now - CONFIG.monitor.window;
          const fmt = (t) => { const d = new Date(t * 1000).toISOString(); return d.replace("T", " ").slice(0, 19); };
          const appid = env.COS_BUCKET.split("-").slice(-1)[0];
          const dims = [{ Name: "appid", Value: appid }, { Name: "bucket", Value: env.COS_BUCKET }];
          const tfBody = { Namespace: CONFIG.monitor.namespace, MetricName: CONFIG.monitor.metric, Period: CONFIG.monitor.period, StartTime: fmt(begin), EndTime: fmt(now), Instances: [{ Dimensions: dims }] };
          const tfRes = await qcloudGetMonitor(env, tfBody);
          const response = tfRes?.Response;
          if (Array.isArray(response?.DataPoints)) traffic = response.DataPoints;
          else if (response?.Error) monitorError = `${response.Error.Code}:${response.Error.Message}`;
          else monitorError = "invalid monitor response";
        } catch (monErr) { monitorError = (monErr && monErr.message) || String(monErr); }
        let cosCount = null, orphan = null, cosError = null;
        try {
          const keys = await cachedCosKeys(env);
          const referenced = new Set(stats[0].image_paths || []);
          cosCount = keys.length;
          orphan = keys.filter(key => !referenced.has(key)).length;
        } catch (cosErr) { cosError = (cosErr && cosErr.message) || String(cosErr); }
        return json({ foods: totalN, photos: cosCount, photos_db: photosN, orphan, start_date: stats[0].start_date || null, storage: null, traffic, monitor_error: monitorError, cos_error: cosError });
      }
      if (path === "/api/cos-clean" && request.method === "POST") {
        const token = env.CLEANUP_TOKEN;
        if (!token || request.headers.get("x-cleanup-token") !== token) return json({ error: "unauthorized" }, 401);
        const r = await runCosCleanup(env);
        return json(r);
      }
      if (path === "/api/foods" && request.method === "GET") {
        const page = Math.max(Number(url.searchParams.get("page")) || 1, 1);
        const search = (url.searchParams.get("search") || "").trim();
        const category = (url.searchParams.get("category") || "").trim();
        const today = url.searchParams.get("today") === "1";
        const limit = Math.min(Math.max(Number(url.searchParams.get("limit")) || CONFIG.pagination.page_size, 1), CONFIG.pagination.max_page_size);
        const offset = (page - 1) * limit;
        await ensureSchema(sql);
        const params = [];
        const filters = [];
        if (search) {
          params.push(`%${search}%`);
          filters.push("(name ILIKE $1 OR brand_name ILIKE $1 OR origin_country ILIKE $1 OR manufacturer ILIKE $1 OR companions ILIKE $1 OR EXISTS (SELECT 1 FROM jsonb_array_elements(ingredients::jsonb) AS ing WHERE (CASE WHEN jsonb_typeof(ing) = 'string' THEN ing #>> '{}' ELSE ing->>'name' END) ILIKE $1))");
        }
        if (category) {
          params.push(category);
          filters.push(`categories::jsonb ?| ARRAY(SELECT name FROM categories WHERE parentcategories = $${params.length})`);
        }
        const lastModified = "(modify_at::jsonb->>(jsonb_array_length(modify_at::jsonb)-1))";
        if (today) filters.push(`${lastModified} = to_char(now(), 'YYYY-MM-DD')`);
        const base = filters.length ? `FROM foods WHERE ${filters.join(" AND ")}` : "FROM foods";
        const rows = await sql.query(`SELECT COUNT(*) OVER() AS total, id, name, brand_name, price, categories, ingredients, flavors, preference, worth_it, comment, freshness, modify_at, image_path, image_metadata, category_rank, origin_country, manufacturer, nutrition_flags, weight_g, companions ${base} ORDER BY ${lastModified} DESC, id DESC LIMIT ${limit} OFFSET ${offset}`, params);
        let total = Number(rows[0]?.total ?? 0);
        if (!rows.length && offset > 0) {
          total = Number((await sql.query(`SELECT COUNT(*) AS total ${base}`, params))[0].total);
        }
        const items = await Promise.all(rows.map(({ total: _, ...r }) => foodFromRow(env, r)));
        return json({ items, total });
      }
      if (path.startsWith("/api/foods/") && request.method === "GET") {
        const id = Number(path.split("/").pop());
        if (!Number.isInteger(id) || id < 1) return json({ error: "invalid id" }, 400);
        await ensureSchema(sql);
        const rows = await sql.query(`SELECT id, name, brand_name, price, categories, ingredients, flavors, preference, worth_it, comment, freshness, modify_at, image_path, image_metadata, category_rank, origin_country, manufacturer, nutrition_flags, weight_g, companions FROM foods WHERE id = ${id}`, []);
        if (!rows.length) return json({ error: "not found" }, 404);
        return json(await foodFromRow(env, rows[0]));
      }
      if (path === "/api/categories" && request.method === "GET") {
        await ensureSchema(sql);
        const rows = await sql`SELECT id, name, parentcategories FROM categories ORDER BY id`;
        return json({ items: rows });
      }
      if (path === "/api/categories" && request.method === "POST") {
        const body = await request.json();
        const items = Array.isArray(body?.items) ? body.items : [];
        if (!items.length) return json({ error: "empty items" }, 400);
        if (items.some(item => !item || typeof item.name !== "string" || (item.parentcategories !== undefined && typeof item.parentcategories !== "string"))) return json({ error: "invalid category" }, 400);
        await ensureSchema(sql);
        let n = 0;
        for (const it of items) {
          const name = (it.name || "").trim();
          if (!name) continue;
          await sql`INSERT INTO categories (name, parentcategories) VALUES (${name}, ${(it.parentcategories || "").trim()}) ON CONFLICT (name) DO UPDATE SET parentcategories = EXCLUDED.parentcategories`;
          n += 1;
        }
        return json({ processed: n });
      }
      if (path === "/api/ingredients" && request.method === "GET") {
        const search = (url.searchParams.get("search") || "").trim();
        const page = Math.max(Number(url.searchParams.get("page")) || 1, 1);
        const pageSize = CONFIG.pagination.ingredient_page_size;
        const limit = Math.min(Math.max(Number(url.searchParams.get("limit")) || pageSize, 1), pageSize);
        const offset = (page - 1) * limit;
        await ensureSchema(sql);
        const where = search ? "WHERE name ILIKE $1" : "";
        const params = search ? [`%${search}%`] : [];
        const totalRes = await sql.query(`SELECT COUNT(*) AS total FROM ingredients ${where}`, params);
        const total = Number(totalRes[0].total);
        const rows = await sql.query(`SELECT id, name FROM ingredients ${where} ORDER BY id LIMIT ${limit} OFFSET ${offset}`, params);
        return json({ items: rows, total, page, limit });
      }
      if (path === "/api/upload" && request.method === "POST") {
        const form = await request.formData();
        const file = form.get("image");
        if (!file || typeof file.arrayBuffer !== "function") return json({ error: "image required" }, 400);
        if (file.type && !file.type.startsWith("image/")) return json({ error: "image type required" }, 400);
        if (file.size > CONFIG.image.max_upload_bytes) return json({ error: "image too large" }, 413);
        const extMatch = (file.name || "").match(/\.([a-z0-9]+)$/i);
        const ext = extMatch ? "." + extMatch[1].toLowerCase() : ".jpg";
        const key = CONFIG.storage.prefix + crypto.randomUUID() + ext;
        await cosPut(env, key, file, file.type || "image/jpeg");
        const buf = await file.arrayBuffer();
        return json({ path: key, metadata: parseMeta(buf) });
      }
      if (path === "/api/ingredients" && request.method === "POST") {
        const body = await request.json();
        const name = typeof body?.name === "string" ? body.name.trim() : "";
        if (!name) return json({ error: "name required" }, 400);
        await ensureSchema(sql);
        const rows = await sql`INSERT INTO ingredients (name) VALUES (${name}) ON CONFLICT (name) DO UPDATE SET name = EXCLUDED.name RETURNING id, name`;
        return json(rows[0], 201);
      }
      if (path === "/api/foods" && request.method === "POST") {
        const item = await request.json();
        if (!item || typeof item !== "object" || Array.isArray(item)) return json({ error: "invalid body" }, 400);
        if (!PREFERENCE_VALUES.has(item.preference)) return json({ error: "invalid preference" }, 400);
        if (item.freshness != null && !FRESHNESS_VALUES.has(item.freshness)) return json({ error: "invalid freshness" }, 400);
        if (["name", "brand_name", "image_path", "origin_country", "manufacturer", "weight_g", "companions"].some(key => item[key] != null && typeof item[key] !== "string")) return json({ error: "invalid text field" }, 400);
        if (["categories", "ingredients", "flavors"].some(key => !Array.isArray(item[key])) || (item.comment != null && !Array.isArray(item.comment))) return json({ error: "invalid list field" }, 400);
        if (item.nutrition_flags != null && (!Array.isArray(item.nutrition_flags) || item.nutrition_flags.some(flag => !NUTRITION_FLAGS.has(flag)))) return json({ error: "invalid nutrition flags" }, 400);
        const price = normalizePrice(item.price);
        if (price === undefined) return json({ error: "invalid price" }, 400);
        const clientKey = typeof item.client_key === "string" ? item.client_key.trim() : "";
        if (clientKey.length > 64) return json({ error: "client_key too long" }, 400);
        await ensureSchema(sql);
        const rows = await sql`INSERT INTO foods (name, brand_name, price, categories, ingredients, flavors, preference, worth_it, freshness, modify_at, comment, image_path, image_metadata, client_key, origin_country, manufacturer, nutrition_flags, weight_g, companions) VALUES (${item.name || ""}, ${item.brand_name || ""}, ${price}, ${JSON.stringify(item.categories)}, ${JSON.stringify(item.ingredients)}, ${JSON.stringify(item.flavors)}, ${item.preference}, ${worthItValue(item.worth_it)}, ${item.freshness ?? ""}, jsonb_build_array(to_char(now(), 'YYYY-MM-DD'))::text, ${JSON.stringify(item.comment || [])}, ${item.image_path || ""}, ${JSON.stringify(item.image_metadata || {})}, ${clientKey}, ${item.origin_country || ""}, ${item.manufacturer || ""}, ${JSON.stringify(item.nutrition_flags ?? [])}, ${item.weight_g ?? ""}, ${item.companions ?? ""}) ON CONFLICT (client_key) WHERE client_key <> '' DO NOTHING RETURNING id`;
        let newId = rows[0] ? rows[0].id : null;
        if (newId === null && clientKey) {
          const existing = await sql`SELECT id FROM foods WHERE client_key = ${clientKey}`;
          newId = existing[0] ? existing[0].id : null;
        }
        return json({ id: newId });
      }
      if (path.startsWith("/api/foods/") && request.method === "PATCH") {
        const id = Number(path.split("/").pop());
        if (!Number.isInteger(id) || id < 1) return json({ error: "invalid id" }, 400);
        const item = await request.json();
        if (!item || typeof item !== "object" || Array.isArray(item)) return json({ error: "invalid body" }, 400);
        const f = item.fields !== undefined ? item.fields : { comment: item.comment };
        if (!f || typeof f !== "object" || Array.isArray(f) || (f.preference !== undefined && !PREFERENCE_VALUES.has(f.preference))) return json({ error: "invalid fields" }, 400);
        if (["name", "brand_name", "image_path", "origin_country", "manufacturer", "weight_g", "companions"].some(key => f[key] !== undefined && typeof f[key] !== "string")) return json({ error: "invalid text field" }, 400);
        if (["categories", "ingredients", "flavors", "comment"].some(key => f[key] !== undefined && !Array.isArray(f[key]))) return json({ error: "invalid list field" }, 400);
        if (f.nutrition_flags !== undefined && f.nutrition_flags !== null && (!Array.isArray(f.nutrition_flags) || f.nutrition_flags.some(flag => !NUTRITION_FLAGS.has(flag)))) return json({ error: "invalid nutrition flags" }, 400);
        if (f.image_metadata !== undefined && (!f.image_metadata || typeof f.image_metadata !== "object" || Array.isArray(f.image_metadata))) return json({ error: "invalid image metadata" }, 400);
        if (f.category_rank !== undefined && (!f.category_rank || typeof f.category_rank !== "object" || Array.isArray(f.category_rank))) return json({ error: "invalid category rank" }, 400);
        if (f.worth_it !== undefined && f.worth_it !== null && typeof f.worth_it !== "boolean") return json({ error: "invalid worth_it" }, 400);
        if (f.freshness !== undefined && f.freshness !== null && !FRESHNESS_VALUES.has(f.freshness)) return json({ error: "invalid freshness" }, 400);
        let price;
        if (f.price !== undefined) {
          price = normalizePrice(f.price);
          if (price === undefined) return json({ error: "invalid price" }, 400);
        }
        const columnValues = [
          ["name", f.name],
          ["brand_name", f.brand_name],
          ["origin_country", f.origin_country],
          ["manufacturer", f.manufacturer],
          ["price", price],
          ["categories", f.categories !== undefined ? JSON.stringify(f.categories) : undefined],
          ["ingredients", f.ingredients !== undefined ? JSON.stringify(f.ingredients) : undefined],
          ["flavors", f.flavors !== undefined ? JSON.stringify(f.flavors) : undefined],
          ["preference", f.preference],
          ["comment", f.comment !== undefined ? JSON.stringify(f.comment) : undefined],
          ["worth_it", f.worth_it !== undefined ? worthItValue(f.worth_it) : undefined],
          ["freshness", f.freshness !== undefined ? (f.freshness ?? "") : undefined],
          ["image_path", f.image_path],
          ["image_metadata", f.image_metadata !== undefined ? JSON.stringify(f.image_metadata) : undefined],
          ["category_rank", f.category_rank !== undefined ? JSON.stringify(f.category_rank) : undefined],
          ["nutrition_flags", f.nutrition_flags !== undefined ? JSON.stringify(f.nutrition_flags ?? []) : undefined],
          ["weight_g", f.weight_g !== undefined ? (f.weight_g ?? "") : undefined],
          ["companions", f.companions !== undefined ? (f.companions ?? "") : undefined],
        ].filter(column => column[1] !== undefined);
        if (!columnValues.length) return json({ error: "fields required" }, 400);
        const assignments = columnValues.map((column, index) => column[0] + " = $" + (index + 2)).join(", ");
        // 仅保存排序时不追加 modify_at：调排名不算复购
        const rankOnly = columnValues.length === 1 && columnValues[0][0] === "category_rank";
        const modifyAtSql = rankOnly ? "" : ", modify_at = (SELECT CASE WHEN modify_at::jsonb ? to_char(now(), 'YYYY-MM-DD') THEN modify_at ELSE (modify_at::jsonb || to_jsonb(to_char(now(), 'YYYY-MM-DD')))::text END)";
        const queryText = "UPDATE foods SET " + assignments + modifyAtSql + " WHERE id = $1 RETURNING id";
        await ensureSchema(sql);
        const rows = await sql.query(queryText, [id, ...columnValues.map(column => column[1])]);
        if (!rows.length) return json({ error: "not found" }, 404);
        return json({ id });
      }
      if (path.startsWith("/api/foods/") && request.method === "DELETE") {
        const id = Number(path.split("/").pop());
        if (!Number.isInteger(id) || id < 1) return json({ error: "invalid id" }, 400);
        await ensureSchema(sql);
        const rows = await sql`DELETE FROM foods WHERE id = ${id} RETURNING id`;
        if (!rows.length) return json({ error: "not found" }, 404);
        return json({ id });
      }
      if (path === "/api/tracks" && request.method === "POST") {
        const body = await request.json();
        const points = Array.isArray(body?.points) ? body.points : [];
        if (!points.length) return json({ error: "points required" }, 400);
        if (points.length > CONFIG.tracking.max_points) return json({ error: `too many points, max ${CONFIG.tracking.max_points}` }, 400);
        const values = [];
        const params = [];
        let idx = 1;
        for (const p of points) {
          if (!p || typeof p !== "object") return json({ error: "invalid point" }, 400);
          const lat = Number(p.lat), lng = Number(p.lng), ts = Number(p.ts);
          if (!Number.isFinite(lat) || !Number.isFinite(lng) || !Number.isFinite(ts)) return json({ error: "invalid point" }, 400);
          if (lat < -90 || lat > 90 || lng < -180 || lng > 180) return json({ error: "invalid coordinate" }, 400);
          values.push("($" + idx + ", $" + (idx + 1) + ", $" + (idx + 2) + ", to_timestamp($" + (idx + 3) + " / 1000.0), $" + (idx + 4) + ", $" + (idx + 5) + ", $" + (idx + 6) + ")");
          const accuracy = p.acc == null ? null : Number(p.acc);
          if (accuracy !== null && (!Number.isFinite(accuracy) || accuracy < 0)) return json({ error: "invalid accuracy" }, 400);
          // 三个可选扩展字段：缺键（旧版 App/旧待传点）= NULL；非有限值宽松转 NULL 而非 400，避免单个坏点卡死上传队列
          const alt = p.alt == null ? null : Number(p.alt);
          const speed = p.speed == null ? null : Number(p.speed);
          const heading = p.heading == null ? null : Number(p.heading);
          params.push(lat, lng, accuracy, ts, Number.isFinite(alt) ? alt : null, Number.isFinite(speed) ? speed : null, Number.isFinite(heading) ? heading : null);
          idx += 7;
        }
        await ensureSchema(sql);
        await sql.query("INSERT INTO track_points (lat, lng, accuracy, recorded_at, altitude, speed, heading) VALUES " + values.join(", "), params);
        return json({ inserted: points.length });
      }
      if (path === "/api/tracks" && request.method === "GET") {
        const day = url.searchParams.get("day");
        if (!day || !/^\d{4}-\d{2}-\d{2}$/.test(day)) return json({ error: "day required (YYYY-MM-DD)" }, 400);
        // 点存 UTC（GPX 模型），"属于哪天"由客户端本地时区推导：tz=本地相对 UTC 的分钟偏移（东八区=480），缺省 0 维持 UTC 切日
        const tz = clampTz(url.searchParams.get("tz"));
        await ensureSchema(sql);
        const rows = await sql`SELECT lat, lng, accuracy, EXTRACT(EPOCH FROM recorded_at) * 1000 AS ts FROM track_points WHERE recorded_at >= (${day}::timestamp - interval '1 minute' * ${tz}) AND recorded_at < ((${day}::timestamp - interval '1 minute' * ${tz}) + interval '1 day') ORDER BY recorded_at ASC`;
        return json({ day, points: rows });
      }
      if (path === "/api/tracks/days" && request.method === "GET") {
        const tz = clampTz(url.searchParams.get("tz"));
        await ensureSchema(sql);
        const rows = await sql`SELECT to_char(recorded_at + interval '1 minute' * ${tz}, 'YYYY-MM-DD') AS day, COUNT(*)::int AS points FROM track_points GROUP BY day ORDER BY day DESC LIMIT ${CONFIG.tracking.days_limit}`;
        return json({ days: rows });
      }
      if (path === "/api/quotes" && request.method === "GET") {
        // created_at 存 UTC 全精度，展示时刻由客户端时区推导：tz=本地相对 UTC 的分钟偏移（东八区=480），缺省 0 维持 UTC
        const tz = clampTz(url.searchParams.get("tz"));
        await ensureSchema(sql);
        const rows = await sql`SELECT id, text, note, to_char(created_at + interval '1 minute' * ${tz}, 'YYYY-MM-DD HH24:MI') AS day FROM quotes ORDER BY created_at DESC, id DESC LIMIT 500`;
        return json({ items: rows, total: rows.length });
      }
      if (path === "/api/quotes" && request.method === "POST") {
        const body = await request.json();
        const text = typeof body?.text === "string" ? body.text.trim() : "";
        const note = typeof body?.note === "string" ? body.note.trim() : "";
        if (!text) return json({ error: "text required" }, 400);
        if (text.length > 2000 || note.length > 500) return json({ error: "too long" }, 400);
        const clientKey = typeof body?.client_key === "string" ? body.client_key.trim() : "";
        if (clientKey.length > 64) return json({ error: "client_key too long" }, 400);
        await ensureSchema(sql);
        const rows = await sql`INSERT INTO quotes (text, note, client_key) VALUES (${text}, ${note}, ${clientKey}) ON CONFLICT (client_key) WHERE client_key <> '' DO NOTHING RETURNING id`;
        let newId = rows[0] ? rows[0].id : null;
        if (newId === null && clientKey) {
          const existing = await sql`SELECT id FROM quotes WHERE client_key = ${clientKey}`;
          newId = existing[0] ? existing[0].id : null;
        }
        return json({ id: newId }, 201);
      }
      if (path.startsWith("/api/quotes/") && request.method === "DELETE") {
        const id = Number(path.split("/").pop());
        if (!Number.isInteger(id) || id < 1) return json({ error: "invalid id" }, 400);
        await ensureSchema(sql);
        const rows = await sql`DELETE FROM quotes WHERE id = ${id} RETURNING id`;
        if (!rows.length) return json({ error: "not found" }, 404);
        return json({ id });
      }
      return json({ error: "not found" }, 404);
    } catch (e) {
      console.error(e);
      return json({ error: "internal server error" }, 500);
    }
  },
};
