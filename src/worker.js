// MyFood Cloudflare Worker - API gateway
import { neon } from "@neondatabase/serverless";

const CONFIG = {
  pagination: { page_size: 10, ingredient_page_size: 200, max_page_size: 50, scroll_threshold: 160 },
  image: { max_dimension: 1600, quality: 0.8, signed_url_expiry: 604800, upload_signed_url_expiry: 3600, upload_timeout: 90000, client_upload_timeout: 100000, max_upload_bytes: 20 * 1024 * 1024 },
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
};

const PREFERENCE_VALUES = new Set(Object.values(CONFIG.preferences).map(item => item.value));
const EXIF_LIMITS = { ifdEntries: 64, gpsEntries: 32, asciiLength: 256 };
const CORS_HEADERS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Methods": "GET, POST, PATCH, OPTIONS",
  "Access-Control-Allow-Headers": "Content-Type",
};

let trackTablePromise;
function ensureTrackTable(sql) {
  if (!trackTablePromise) {
    trackTablePromise = (async () => {
      await sql`CREATE TABLE IF NOT EXISTS track_points (
        id BIGSERIAL PRIMARY KEY,
        lat DOUBLE PRECISION NOT NULL,
        lng DOUBLE PRECISION NOT NULL,
        accuracy DOUBLE PRECISION,
        recorded_at TIMESTAMPTZ NOT NULL DEFAULT now()
      )`;
      await sql`CREATE INDEX IF NOT EXISTS track_points_day_idx ON track_points (recorded_at)`;
    })().catch(error => { trackTablePromise = null; throw error; });
  }
  return trackTablePromise;
}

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
  try {
    const a = new Uint8Array(buf);
    // 搜索 Exif\x00\x00 后跟 II/MM 的 TIFF 头
    for (let i = 0; i + 14 <= a.length; i++) {
      if (a[i] === 0x45 && a[i+1] === 0x78 && a[i+2] === 0x69 && a[i+3] === 0x66 && a[i+4] === 0x00 && a[i+5] === 0x00 && ((a[i+6] === 0x49 && a[i+7] === 0x49) || (a[i+6] === 0x4d && a[i+7] === 0x4d))) { return parseTiff(new DataView(buf), i + 6); }
    }
  } catch (e) {}
  return {};
}
function parseMeta(buf) {
  try {
    const b = new Uint8Array(buf);
    if (buf.byteLength >= 12 && String.fromCharCode(b[4], b[5], b[6], b[7]) === "ftyp") {
      const brand = String.fromCharCode(b[8], b[9], b[10], b[11]);
      if (brand === "heic" || brand === "heix" || brand === "hevc" || brand === "mif1" || brand === "avif") return parseHeicExif(buf);
    }
    return parseJpegExif(buf);
  } catch (e) { return {}; }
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
          return parseTiff(dv, off + 10, buf.byteLength);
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

async function cosSignedUrl(env, key) {
  if (!key) return "";
  const { secretId, secretKey, host } = cosConfig(env);
  const path = "/" + key;
  const formatStr = `get
${path}

host=${host}
`;
  const sha1Hex = await sha1HexStr(formatStr);
  const now = Math.floor(Date.now() / 1000) - 60;
  const end = now + CONFIG.image.signed_url_expiry;
  const signTime = `${now};${end}`;
  const strToSign = `sha1
${signTime}
${sha1Hex}
`;
  const signKey = await hmacSha1(signTime, secretKey);
  const signature = await hmacSha1(strToSign, signKey);
  const q = `q-sign-algorithm=sha1&q-ak=${secretId}&q-sign-time=${signTime}&q-key-time=${signTime}&q-header-list=host&q-url-param-list=&q-signature=${signature}`;
  return `https://${host}/${key}?${q}`;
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
  await sql`INSERT INTO cleanup_log (cos_count, db_count, orphan_count, deleted_keys, failed_keys) VALUES (${keys.length}, ${referenced.size}, ${orphans.length}, ${deleted}, ${failed})`;
  return { cos: keys.length, db: referenced.size, orphan: orphans.length, deleted, failed };
}

async function cosDeleteObject(env, key) {
  if (!key.startsWith(CONFIG.storage.prefix)) return false;
  const { secretId, secretKey, host } = cosConfig(env);
  const path = "/" + key;
  const formatStr = `delete\n${path}\n\nhost=${host}\n`;
  const sha1Hex = await sha1HexStr(formatStr);
  const now = Math.floor(Date.now() / 1000) - 60;
  const end = now + CONFIG.storage.signature_expiry;
  const signTime = `${now};${end}`;
  const strToSign = `sha1\n${signTime}\n${sha1Hex}\n`;
  const signKey = await hmacSha1(signTime, secretKey);
  const signature = await hmacSha1(strToSign, signKey);
  const q = `q-sign-algorithm=sha1&q-ak=${secretId}&q-sign-time=${signTime}&q-key-time=${signTime}&q-header-list=host&q-url-param-list=&q-signature=${signature}`;
  const res = await fetch(`https://${host}/${encodeURI(key)}?${q}`, { method: "DELETE", headers: { "User-Agent": "myfood-worker" } });
  return res.ok;
}
let cosObjectsCache = null;
async function cosListQuery(env, marker) {
  const { secretId, secretKey, host } = cosConfig(env);
  const path = "/";
  const formatStr = `get\n${path}\n\nhost=${host}\n`;
  const sha1Hex = await sha1HexStr(formatStr);
  const now = Math.floor(Date.now() / 1000) - 60;
  const end = now + CONFIG.storage.signature_expiry;
  const signTime = `${now};${end}`;
  const strToSign = `sha1\n${signTime}\n${sha1Hex}\n`;
  const signKey = await hmacSha1(signTime, secretKey);
  const signature = await hmacSha1(strToSign, signKey);
  const params = new URLSearchParams({ "max-keys": String(CONFIG.storage.page_size), prefix: CONFIG.storage.prefix, "q-sign-algorithm": "sha1", "q-ak": secretId, "q-sign-time": signTime, "q-key-time": signTime, "q-header-list": "host", "q-url-param-list": "", "q-signature": signature });
  if (marker) params.set("marker", marker);
  return params.toString();
}
async function cosObjectKeys(env, useCache = false) {
  const { host } = cosConfig(env);
  const now = Date.now();
  if (useCache && cosObjectsCache && cosObjectsCache.host === host && now - cosObjectsCache.ts < CONFIG.storage.count_cache_ms) return cosObjectsCache.keys;
  const keys = await listCosKeys(env);
  if (useCache) cosObjectsCache = { host, ts: now, keys };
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
  const { secretId, secretKey, host } = cosConfig(env);
  const path = "/" + key;
  const formatStr = `put
${path}

host=${host}
`;
  const sha1Hex = await sha1HexStr(formatStr);
  const now = Math.floor(Date.now() / 1000) - 60;
  const end = now + CONFIG.image.upload_signed_url_expiry;
  const signTime = `${now};${end}`;
  const strToSign = `sha1
${signTime}
${sha1Hex}
`;
  const signKey = await hmacSha1(signTime, secretKey);
  const signature = await hmacSha1(strToSign, signKey);
  const auth = `q-sign-algorithm=sha1&q-ak=${secretId}&q-sign-time=${signTime}&q-key-time=${signTime}&q-header-list=host&q-url-param-list=&q-signature=${signature}`;
  const url = `https://${host}/${encodeURI(key)}`;
  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), CONFIG.image.upload_timeout);
  try {
    const response = await fetch(url, { method: "PUT", headers: { Authorization: auth, "Content-Type": contentType }, body, signal: controller.signal });
    if (!response.ok) throw new Error(`COS upload failed: ${response.status}`);
  } catch (e) {
    if (e.name === "AbortError") throw new Error("COS upload timeout");
    throw e;
  } finally {
    clearTimeout(timeout);
  }
}

async function foodFromRow(env, r) {
  const modifyAt = JSON.parse(r.modify_at || "[]");
  return {
    ...r,
    price: readPrice(r.price),
    ingredients: JSON.parse(r.ingredients),
    flavors: JSON.parse(r.flavors),
    categories: JSON.parse(r.categories),
    image_path: r.image_path ? await cosSignedUrl(env, r.image_path) : "",
    image_metadata: JSON.parse(r.image_metadata),
    category_rank: JSON.parse(r.category_rank || "{}"),
    modify_at: modifyAt,
    comment: JSON.parse(r.comment),
    repurchase: Math.max(0, modifyAt.length - 1),
  };
}

function normalizePrice(value) {
  if (value === null || value === "") return null;
  const price = Array.isArray(value) ? value : [value];
  if (!price.length) return null;
  const original = price[0] !== null && price[0] !== "" ? Number(price[0]) : null;
  const discount = price[1] !== undefined && price[1] !== null && price[1] !== "" ? Number(price[1]) : null;
  if ((original !== null && (!Number.isFinite(original) || original < 0)) || (discount !== null && (!Number.isFinite(discount) || discount < 0))) return undefined;
  if (original === null && discount === null) return null;
  return JSON.stringify([original, discount]);
}

function readPrice(value) {
  if (value === null) return null;
  if (!Array.isArray(value)) return [Number(value), null];
  const original = value[0] !== undefined && value[0] !== null && value[0] !== "" ? Number(value[0]) : null;
  const discount = value[1] !== undefined && value[1] !== null && value[1] !== "" ? Number(value[1]) : null;
  return original === null && discount === null ? null : [original, discount];
}

function worthItValue(value) {
  return value === true ? "yes" : value === false ? "no" : "";
}

let schemaPromise;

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
  // 全部 DDL 合并为单条 DO 块:免费版 isolate 频繁回收,冷启动原来要 17 次串行 neon RTT
  // (单请求 5s+,详情页串行 3 个请求叠加成"加载很久"),合并后冷启动只花 1 次。
  // 内部嵌套的迁移 DO 块用 $$,外层用 $schema$ 避免终止符冲突。
  await sql`DO $schema$ BEGIN
    CREATE TABLE IF NOT EXISTS foods (id SERIAL PRIMARY KEY, name VARCHAR(255) NOT NULL, brand_name VARCHAR(255) NOT NULL DEFAULT '', price JSONB, categories TEXT NOT NULL DEFAULT '[]', ingredients TEXT NOT NULL, flavors TEXT NOT NULL, preference VARCHAR(32) NOT NULL, modify_at TEXT NOT NULL DEFAULT '[]', image_path VARCHAR(500) NOT NULL DEFAULT '', image_metadata TEXT NOT NULL DEFAULT '{}', client_key VARCHAR(64) NOT NULL DEFAULT '');
    ALTER TABLE foods ADD COLUMN IF NOT EXISTS client_key VARCHAR(64) NOT NULL DEFAULT '';
    ALTER TABLE foods ADD COLUMN IF NOT EXISTS comment TEXT NOT NULL DEFAULT '[]';
    ALTER TABLE foods ADD COLUMN IF NOT EXISTS worth_it VARCHAR(4) NOT NULL DEFAULT '';
    DO $$ BEGIN IF EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'foods' AND column_name = 'price' AND data_type = 'numeric') THEN ALTER TABLE foods ALTER COLUMN price DROP DEFAULT; ALTER TABLE foods ALTER COLUMN price TYPE JSONB USING CASE WHEN price IS NULL THEN NULL ELSE jsonb_build_array(price) END; END IF; END $$;
    ALTER TABLE foods ADD COLUMN IF NOT EXISTS modify_at TEXT NOT NULL DEFAULT '[]';
    ALTER TABLE foods ADD COLUMN IF NOT EXISTS category_rank TEXT NOT NULL DEFAULT '{}';
    DO $$ BEGIN IF EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'foods' AND column_name = 'created_at') THEN UPDATE foods SET modify_at = jsonb_build_array(to_char(created_at, 'YYYY-MM-DD'))::text WHERE modify_at = '[]'; END IF; END $$;
    ALTER TABLE foods DROP COLUMN IF EXISTS repurchase_count;
    ALTER TABLE foods DROP COLUMN IF EXISTS created_at;
    UPDATE foods AS food SET client_key = '' WHERE client_key <> '' AND EXISTS (SELECT 1 FROM foods AS earlier WHERE earlier.client_key = food.client_key AND earlier.id < food.id);
    CREATE UNIQUE INDEX IF NOT EXISTS foods_client_key_unique ON foods (client_key) WHERE client_key <> '';
    CREATE TABLE IF NOT EXISTS categories (id SERIAL PRIMARY KEY, name VARCHAR(255) UNIQUE NOT NULL, parentcategories VARCHAR(255) NOT NULL DEFAULT '');
    CREATE TABLE IF NOT EXISTS ingredients (id SERIAL PRIMARY KEY, name VARCHAR(255) UNIQUE NOT NULL);
    CREATE TABLE IF NOT EXISTS quotes (id SERIAL PRIMARY KEY, text TEXT NOT NULL, note TEXT NOT NULL DEFAULT '', client_key VARCHAR(64) NOT NULL DEFAULT '', created_at TIMESTAMPTZ NOT NULL DEFAULT now());
    ALTER TABLE quotes ADD COLUMN IF NOT EXISTS client_key VARCHAR(64) NOT NULL DEFAULT '';
    UPDATE quotes SET client_key = '' WHERE client_key <> '' AND EXISTS (SELECT 1 FROM quotes AS earlier WHERE earlier.client_key = quotes.client_key AND earlier.id < quotes.id);
    CREATE UNIQUE INDEX IF NOT EXISTS quotes_client_key_unique ON quotes (client_key) WHERE client_key <> '';
    CREATE TABLE IF NOT EXISTS cleanup_log (id SERIAL PRIMARY KEY, ran_at TIMESTAMPTZ DEFAULT now(), cos_count INT, db_count INT, orphan_count INT, deleted_keys TEXT[], failed_keys TEXT[] NOT NULL DEFAULT '{}');
    ALTER TABLE cleanup_log ADD COLUMN IF NOT EXISTS failed_keys TEXT[] NOT NULL DEFAULT '{}';
  END $schema$`;
}

// ponytail: per-isolate schema init; use deployment migrations when schema changes become frequent.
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
      if (path === "/h5pick" && request.method === "GET") {
        const html = `<!DOCTYPE html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>选择照片</title><style>body{font-family:sans-serif;padding:20px}.btn{display:block;width:90%;margin:10px auto;padding:14px;background:#66508f;color:#fff;text-align:center;border-radius:8px;font-size:16px}#info{margin-top:14px;font-size:13px;color:#555;white-space:pre-wrap}</style></head><body><input type="file" id="f" accept="image/*" style="display:none"><div class="btn" onclick="document.getElementById('f').click()">选择照片</div><img id="img" style="max-width:100%;margin-top:10px;display:none"><div id="info"></div><script>document.getElementById("f").addEventListener("change",async function(e){var f=e.target.files[0];if(!f)return;document.getElementById("info").textContent="上传中...";var fd=new FormData();fd.append("image",f);try{var r=await fetch("/api/upload",{method:"POST",body:fd});var res=await r.json();var m=res.metadata||{};document.getElementById("info").textContent="taken_at: "+(m.taken_at||"-")+"\\n经纬: "+(m.latitude?m.latitude+","+m.longitude:"-")+"\\npath: "+res.path;document.getElementById("img").style.display="block";document.getElementById("img").src="https://"+location.host+"/"+res.path;if(window.webkit&&window.webkit.messageHandlers&&window.webkit.messageHandlers.exif){window.webkit.messageHandlers.exif.postMessage(JSON.stringify({path:res.path,metadata:m}));}setTimeout(function(){if(window.weixinJSBridge&&window.weixinJSBridge.postMessage){window.weixinJSBridge.postMessage({exif:JSON.stringify({path:res.path,metadata:m})});window.weixinJSBridge.invoke("postMessage",{data:JSON.stringify({path:res.path,metadata:m})});}},500);}catch(err){document.getElementById("info").textContent="失败:"+err;}});</script></body></html>`;
        return new Response(html, { status: 200, headers: { "Content-Type": "text/html; charset=utf-8", "Access-Control-Allow-Origin": "*", "Cache-Control": "no-store" } });
      }
      if (request.method === "OPTIONS") return new Response(null, { status: 204, headers: CORS_HEADERS });
      if (path === "/api/config") {
        return json({ pagination: CONFIG.pagination, image: CONFIG.image, tracking: CONFIG.tracking, flavor_scale: CONFIG.flavor_scale, preferences: CONFIG.preferences, flavors: CONFIG.flavors });
      }
      if (path === "/api/version") {
        return json(await latestRelease(env));
      }
      if (typeof env.DATABASE_URL !== "string" || !env.DATABASE_URL) throw new Error("DATABASE_URL missing");
      const sql = neon(env.DATABASE_URL);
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
          const keys = await cosObjectKeys(env, true);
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
      if (path === "/api/migrate-regions") {
        await ensureSchema(sql);
        const map = {"四川菜":"四川省","山东菜":"山东省","浙江菜":"浙江省","江苏菜":"江苏省","广东菜":"广东省","福建菜":"福建省","安徽菜":"安徽省","湖南菜":"湖南省","湖北菜":"湖北省","江西菜":"江西省","山西菜":"山西省","河南菜":"河南省","西北菜":"陕西省","东北菜":"辽宁省","北京菜&天津菜":"北京市","云南菜&贵州菜":"云南省"};
        let updated = 0;
        for (const key of Object.keys(map)) {
          const r = await sql`UPDATE categories SET parentcategories = ${map[key]} WHERE parentcategories = ${key} RETURNING id`;
          updated += r.length;
        }
        const special = {"兰州拉面":"甘肃省","狗不理包子":"天津市","十八街麻花":"天津市","耳朵眼炸糕":"天津市","酸汤鱼":"贵州省","丝娃娃":"贵州省","雷家豆腐圆子":"贵州省","花江狗肉":"贵州省"};
        for (const key of Object.keys(special)) {
          const r = await sql`UPDATE categories SET parentcategories = ${special[key]} WHERE name = ${key} RETURNING id`;
          updated += r.length;
        }
        return json({ updated });
      }
      if (path === "/api/foods" && request.method === "GET") {
        const page = Math.max(Number(url.searchParams.get("page")) || 1, 1);
        const search = (url.searchParams.get("search") || "").trim();
        const category = (url.searchParams.get("category") || "").trim();
        const today = url.searchParams.get("today") === "1";
        const limit = Math.min(Math.max(Number(url.searchParams.get("limit")) || CONFIG.pagination.page_size, 1), CONFIG.pagination.max_page_size);
        const offset = (page - 1) * limit;
        await ensureSchema(sql);
        const searchLike = `%${search}%`;
        const catFilter = category ? ` AND categories::jsonb ?| ARRAY(SELECT name FROM categories WHERE parentcategories = $4)` : "";
        const params = [searchLike, searchLike, searchLike];
        if (category) params.push(category);
        const base = `FROM foods WHERE (name ILIKE $1 OR brand_name ILIKE $2 OR EXISTS (SELECT 1 FROM jsonb_array_elements(ingredients::jsonb) AS ing WHERE (CASE WHEN jsonb_typeof(ing) = 'string' THEN ing #>> '{}' ELSE ing->>'name' END) ILIKE $3))${catFilter}${today ? " AND (modify_at::jsonb->>(jsonb_array_length(modify_at::jsonb)-1)) = to_char(now(), 'YYYY-MM-DD')" : ''}`;
        // COUNT 并进窗口函数:同一 WHERE 只打一次 neon(分页 total 取首行,空结果为 0);解构剔除避免 total 泄漏进 items
        const rows = await sql.query(`SELECT COUNT(*) OVER() AS total, id, name, brand_name, price, categories, ingredients, flavors, preference, worth_it, comment, modify_at, image_path, image_metadata, category_rank ${base} ORDER BY (modify_at::jsonb->>(jsonb_array_length(modify_at::jsonb)-1)) DESC, id DESC LIMIT ${limit} OFFSET ${offset}`, params);
        const total = rows.length ? Number(rows[0].total) : 0;
        const items = await Promise.all(rows.map(({ total: _, ...r }) => foodFromRow(env, r)));
        return json({ items, total });
      }
      if (path.startsWith("/api/foods/") && request.method === "GET") {
        const id = Number(path.split("/").pop());
        if (!Number.isInteger(id) || id < 1) return json({ error: "invalid id" }, 400);
        await ensureSchema(sql);
        const rows = await sql.query(`SELECT id, name, brand_name, price, categories, ingredients, flavors, preference, worth_it, comment, modify_at, image_path, image_metadata, category_rank FROM foods WHERE id = ${id}`, []);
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
        const items = Array.isArray(body.items) ? body.items : [];
        if (!items.length) return json({ error: "empty items" }, 400);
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
        if (["name", "brand_name", "image_path"].some(key => item[key] != null && typeof item[key] !== "string")) return json({ error: "invalid text field" }, 400);
        if (["categories", "ingredients", "flavors"].some(key => !Array.isArray(item[key])) || (item.comment != null && !Array.isArray(item.comment))) return json({ error: "invalid list field" }, 400);
        const price = normalizePrice(item.price);
        if (price === undefined) return json({ error: "invalid price" }, 400);
        const clientKey = typeof item.client_key === "string" ? item.client_key.trim() : "";
        if (clientKey.length > 64) return json({ error: "client_key too long" }, 400);
        await ensureSchema(sql);
        const rows = await sql`INSERT INTO foods (name, brand_name, price, categories, ingredients, flavors, preference, worth_it, modify_at, comment, image_path, image_metadata, client_key) VALUES (${item.name || ""}, ${item.brand_name || ""}, ${price}, ${JSON.stringify(item.categories)}, ${JSON.stringify(item.ingredients)}, ${JSON.stringify(item.flavors)}, ${item.preference}, ${worthItValue(item.worth_it)}, jsonb_build_array(to_char(now(), 'YYYY-MM-DD'))::text, ${JSON.stringify(item.comment || [])}, ${item.image_path || ""}, ${JSON.stringify(item.image_metadata || {})}, ${clientKey}) ON CONFLICT (client_key) WHERE client_key <> '' DO NOTHING RETURNING id`;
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
        await ensureSchema(sql);
        let rows;
        if (item.fields !== undefined) {
          const f = item.fields;
          if (!f || typeof f !== "object" || Array.isArray(f) || (f.preference !== undefined && !PREFERENCE_VALUES.has(f.preference))) return json({ error: "invalid fields" }, 400);
          if (["name", "brand_name", "image_path"].some(key => f[key] !== undefined && typeof f[key] !== "string")) return json({ error: "invalid text field" }, 400);
          if (["categories", "ingredients", "flavors", "comment"].some(key => f[key] !== undefined && !Array.isArray(f[key]))) return json({ error: "invalid list field" }, 400);
          if (f.image_metadata !== undefined && (!f.image_metadata || typeof f.image_metadata !== "object" || Array.isArray(f.image_metadata))) return json({ error: "invalid image metadata" }, 400);
          if (f.category_rank !== undefined && (!f.category_rank || typeof f.category_rank !== "object" || Array.isArray(f.category_rank))) return json({ error: "invalid category rank" }, 400);
          if (f.worth_it !== undefined && f.worth_it !== null && typeof f.worth_it !== "boolean") return json({ error: "invalid worth_it" }, 400);
          let price;
          if (f.price !== undefined) {
            price = normalizePrice(f.price);
            if (price === undefined) return json({ error: "invalid price" }, 400);
          }
          const columnValues = [
            ["name", f.name],
            ["brand_name", f.brand_name],
            ["price", price],
            ["categories", f.categories !== undefined ? JSON.stringify(f.categories) : undefined],
            ["ingredients", f.ingredients !== undefined ? JSON.stringify(f.ingredients) : undefined],
            ["flavors", f.flavors !== undefined ? JSON.stringify(f.flavors) : undefined],
            ["preference", f.preference],
            ["comment", f.comment !== undefined ? JSON.stringify(f.comment) : undefined],
            ["worth_it", f.worth_it !== undefined ? worthItValue(f.worth_it) : undefined],
            ["image_path", f.image_path],
            ["image_metadata", f.image_metadata !== undefined ? JSON.stringify(f.image_metadata) : undefined],
            ["category_rank", f.category_rank !== undefined ? JSON.stringify(f.category_rank) : undefined],
          ].filter(column => column[1] !== undefined);
          if (!columnValues.length) return json({ error: "fields required" }, 400);
          const assignments = columnValues.map((column, index) => column[0] + " = $" + (index + 2)).join(", ");
          // 仅保存排序时不追加 modify_at：调排名不算复购
          const rankOnly = columnValues.length === 1 && columnValues[0][0] === "category_rank";
          const modifyAtSql = rankOnly ? "" : ", modify_at = (SELECT CASE WHEN modify_at::jsonb ? to_char(now(), 'YYYY-MM-DD') THEN modify_at ELSE (modify_at::jsonb || to_jsonb(to_char(now(), 'YYYY-MM-DD')))::text END)";
          const queryText = "UPDATE foods SET " + assignments + modifyAtSql + " WHERE id = $1 RETURNING id";
          rows = await sql.query(queryText, [id, ...columnValues.map(column => column[1])]);
        } else if (item.comment !== undefined) {
          if (!Array.isArray(item.comment)) return json({ error: "invalid comment" }, 400);
          rows = await sql`UPDATE foods SET comment = ${JSON.stringify(item.comment)}, modify_at = (SELECT CASE WHEN modify_at::jsonb ? to_char(now(), 'YYYY-MM-DD') THEN modify_at ELSE (modify_at::jsonb || to_jsonb(to_char(now(), 'YYYY-MM-DD')))::text END) WHERE id = ${id} RETURNING id`;
        } else {
          return json({ error: "fields or comment required" }, 400);
        }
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
        await ensureTrackTable(sql);
        const body = await request.json();
        const points = Array.isArray(body.points) ? body.points : [];
        if (!points.length) return json({ error: "points required" }, 400);
        if (points.length > CONFIG.tracking.max_points) return json({ error: `too many points, max ${CONFIG.tracking.max_points}` }, 400);
        const values = [];
        const params = [];
        let idx = 1;
        for (const p of points) {
          const lat = Number(p.lat), lng = Number(p.lng), ts = Number(p.ts);
          if (!Number.isFinite(lat) || !Number.isFinite(lng) || !Number.isFinite(ts)) return json({ error: "invalid point" }, 400);
          if (lat < -90 || lat > 90 || lng < -180 || lng > 180) return json({ error: "invalid coordinate" }, 400);
          values.push("($" + idx + ", $" + (idx + 1) + ", $" + (idx + 2) + ", to_timestamp($" + (idx + 3) + " / 1000.0))");
          const accuracy = p.acc == null ? null : Number(p.acc);
          if (accuracy !== null && (!Number.isFinite(accuracy) || accuracy < 0)) return json({ error: "invalid accuracy" }, 400);
          params.push(lat, lng, accuracy, ts);
          idx += 4;
        }
        await sql.query("INSERT INTO track_points (lat, lng, accuracy, recorded_at) VALUES " + values.join(", "), params);
        return json({ inserted: points.length });
      }
      if (path === "/api/tracks" && request.method === "GET") {
        await ensureTrackTable(sql);
        const day = url.searchParams.get("day");
        if (!day || !/^\d{4}-\d{2}-\d{2}$/.test(day)) return json({ error: "day required (YYYY-MM-DD)" }, 400);
        const rows = await sql`SELECT lat, lng, accuracy, EXTRACT(EPOCH FROM recorded_at) * 1000 AS ts FROM track_points WHERE recorded_at >= ${day + " 00:00:00"}::timestamp AND recorded_at < (${day + " 00:00:00"}::timestamp + interval '1 day') ORDER BY recorded_at ASC`;
        return json({ day, points: rows });
      }
      if (path === "/api/tracks/days" && request.method === "GET") {
        await ensureTrackTable(sql);
        const rows = await sql`SELECT to_char(recorded_at, 'YYYY-MM-DD') AS day, COUNT(*)::int AS points FROM track_points GROUP BY day ORDER BY day DESC LIMIT ${CONFIG.tracking.days_limit}`;
        return json({ days: rows });
      }
      if (path === "/api/quotes" && request.method === "GET") {
        await ensureSchema(sql);
        const rows = await sql`SELECT id, text, note, to_char(created_at, 'YYYY-MM-DD') AS day FROM quotes ORDER BY created_at DESC, id DESC LIMIT 500`;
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
