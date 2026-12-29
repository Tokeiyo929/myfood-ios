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
  "Access-Control-Allow-Methods": "GET, POST, PUT, PATCH, DELETE, OPTIONS",
  "Access-Control-Allow-Headers": "Content-Type, Authorization, X-Cleanup-Token, X-Owner-App, X-Food-View",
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

async function cosSignedUrl(env, key, expiry = CONFIG.image.signed_url_expiry) {
  const { host, authorization } = await cosAuthorization(env, "get", "/" + key, expiry);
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

const FOOD_COLUMNS = "id, name, brand_name, price, categories, ingredients, flavors, preference, worth_it, comment, freshness, modify_at, image_path, image_metadata, category_rank, origin_country, manufacturer, nutrition_flags, weight_g, companions";
const FOOD_TEXT_FIELDS = ["name", "brand_name", "image_path", "origin_country", "manufacturer", "weight_g", "companions"];

function validFoodText(fields, creating) {
  if (FOOD_TEXT_FIELDS.some(key => fields[key] !== undefined && !(creating && fields[key] === null) && typeof fields[key] !== "string")) return false;
  const weight = fields.weight_g;
  return !weight || (/^\+?(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?$/.test(weight.trim()) && Number.isFinite(Number(weight)));
}

// 与离线 contains 一致。先转义 ILIKE 的特殊字符，再添加两端通配符。
function containsPattern(text) {
  return "%" + text.replace(/[\\%_]/g, "\\$&") + "%";
}

function pagination(params, defaultLimit, maxLimit) {
  const page = Math.max(1, Number(params.get("page") || 1));
  const requested = Number(params.get("limit") || defaultLimit);
  if (!Number.isSafeInteger(page) || !Number.isSafeInteger(requested)) return null;
  const limit = Math.min(maxLimit, Math.max(1, requested || defaultLimit));
  const offset = (page - 1) * limit;
  return Number.isSafeInteger(offset) ? { page, limit, offset } : null;
}

// columns/base/order 只来自固定 SQL 模板。正常翻页一次查询，越界空页单独取总数。
async function queryPage(sql, { columns, base, order, params, paging }) {
  const { limit, offset } = paging;
  const rows = await sql.query(`SELECT COUNT(*) OVER() AS total, ${columns} ${base} ORDER BY ${order} LIMIT ${limit} OFFSET ${offset}`, params);
  let total = Number(rows[0]?.total ?? 0);
  if (!rows.length && offset > 0) {
    total = Number((await sql.query(`SELECT COUNT(*) AS total ${base}`, params))[0].total);
  }
  return { items: rows.map(({ total: _, ...row }) => row), total };
}

// 一条查询内读取版本和对应内容。每页只前进到已交付的变更，下一页可看到期间提交的写入。
async function foodSync(sql, env, params, originView) {
  const after = params.get("after") ?? "0";
  const epoch = params.get("epoch");
  if (!/^\d{1,16}$/.test(after) || !Number.isSafeInteger(Number(after)) ||
      (Number(after) > 0 && !epoch)) return json({ error: "invalid cursor" }, 400);
  const limit = CONFIG.pagination.max_page_size;
  await ensureSchema(sql);
  const rows = await sql.query(`SELECT clock.epoch, clock.revision, c.food_id, c.rev,
      CASE WHEN c.food_id = 0 AND $2::boolean THEN (SELECT coalesce(json_agg(cat ORDER BY cat.id), '[]'::json)
        FROM (SELECT id, name, parentcategories FROM categories) cat) END AS directory,
      ${FOOD_COLUMNS.split(", ").map(col => "f." + col).join(", ")}
    FROM food_sync_clock clock
    LEFT JOIN (SELECT food_id, rev FROM food_sync_changes WHERE rev > $1 ORDER BY rev LIMIT ${limit + 1}) c ON true
    LEFT JOIN foods f ON f.id = c.food_id
    ORDER BY c.rev`, [after, !originView]);
  const head = Number(rows[0].revision);
  if ((epoch && epoch !== rows[0].epoch) || Number(after) > head) return json({ error: "sync_reset" }, 409);
  const page = rows.slice(0, limit).filter(row => row.rev != null);
  const result = { epoch: rows[0].epoch, cursor: Number(page.at(-1)?.rev ?? after),
    head, more: rows.length > limit, items: [], deleted: [] };
  const updates = [];
  for (const { epoch, revision, food_id, rev, directory, ...record } of page) {
    if (food_id === 0) {
      if (originView) result.skippedDirectory = true;
      else result.categories = directory;
    }
    else if (record.id == null) result.deleted.push(food_id);
    else updates.push(foodFromRow(env, record, originView));
  }
  result.items = await Promise.all(updates);
  return json(result);
}

function validDay(day) {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(day) || day.startsWith("0000")) return false;
  const date = new Date(day + "T00:00:00Z");
  return Number.isFinite(date.getTime()) && date.toISOString().slice(0, 10) === day;
}

async function foodFromRow(env, r, originView = false) {
  const modifyAt = JSON.parse(r.modify_at);
  const [original = null, discount = null] = r.price ?? [];
  return {
    ...r,
    price: original === null && discount === null ? null : [original, discount],
    ingredients: JSON.parse(r.ingredients),
    flavors: JSON.parse(r.flavors),
    categories: originView ? undefined : JSON.parse(r.categories),
    nutrition_flags: JSON.parse(r.nutrition_flags),
    image_path: r.image_path ? await cosSignedUrl(env, r.image_path) : "",
    image_metadata: JSON.parse(r.image_metadata),
    category_rank: originView ? undefined : JSON.parse(r.category_rank),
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
// 私有仓库的 Release 需要 GITHUB_TOKEN 读取。刷新失败时回退旧缓存。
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
    -- 单机主写入量小。更新同一行分配序号，锁随事务提交释放，避免序列号与提交顺序相反而漏读。
    CREATE TABLE IF NOT EXISTS food_sync_clock (
      singleton boolean PRIMARY KEY DEFAULT true CHECK (singleton),
      epoch uuid NOT NULL DEFAULT gen_random_uuid(), revision bigint NOT NULL DEFAULT 0
    );
    -- 每个 ID 只保留最近一次修改的序号。删除后索引仍在，左连接为空即删除标记。0 表示类别目录。
    CREATE TABLE IF NOT EXISTS food_sync_changes (
      food_id integer PRIMARY KEY, rev bigint UNIQUE NOT NULL
    );
    INSERT INTO food_sync_clock DEFAULT VALUES ON CONFLICT DO NOTHING;
    IF FOUND THEN
      INSERT INTO food_sync_changes (food_id, rev)
        SELECT id, row_number() OVER (ORDER BY id) FROM (SELECT 0 AS id UNION ALL SELECT id FROM foods) seed;
      UPDATE food_sync_clock SET revision = (SELECT max(rev) FROM food_sync_changes);
    END IF;
    CREATE OR REPLACE FUNCTION record_food_change() RETURNS trigger LANGUAGE plpgsql AS $delta$
    DECLARE target_id integer; next_rev bigint;
    BEGIN
      IF TG_OP = 'UPDATE' AND NEW IS NOT DISTINCT FROM OLD THEN RETURN NULL; END IF;
      IF TG_TABLE_NAME = 'categories' THEN target_id := 0;
      ELSIF TG_OP = 'DELETE' THEN target_id := OLD.id;
      ELSE target_id := NEW.id;
      END IF;
      UPDATE food_sync_clock SET revision = revision + 1 RETURNING revision INTO next_rev;
      INSERT INTO food_sync_changes(food_id, rev) VALUES (target_id, next_rev)
        ON CONFLICT (food_id) DO UPDATE SET rev = EXCLUDED.rev;
      RETURN NULL;
    END
    $delta$;
    CREATE OR REPLACE TRIGGER food_sync_write AFTER INSERT OR UPDATE OR DELETE ON foods
      FOR EACH ROW EXECUTE FUNCTION record_food_change();
    CREATE OR REPLACE TRIGGER food_sync_categories AFTER INSERT OR UPDATE OR DELETE ON categories
      FOR EACH ROW EXECUTE FUNCTION record_food_change();
    CREATE TABLE IF NOT EXISTS ingredients (id SERIAL PRIMARY KEY, name VARCHAR(255) UNIQUE NOT NULL);
    CREATE TABLE IF NOT EXISTS quotes (id SERIAL PRIMARY KEY, text TEXT NOT NULL, note TEXT NOT NULL DEFAULT '', client_key VARCHAR(64) NOT NULL DEFAULT '', created_at TIMESTAMPTZ NOT NULL DEFAULT now());
    CREATE UNIQUE INDEX IF NOT EXISTS quotes_client_key_unique ON quotes (client_key) WHERE client_key <> '';
    CREATE TABLE IF NOT EXISTS track_points (id BIGSERIAL PRIMARY KEY, lat DOUBLE PRECISION NOT NULL, lng DOUBLE PRECISION NOT NULL, accuracy DOUBLE PRECISION, recorded_at TIMESTAMPTZ NOT NULL DEFAULT now(), altitude DOUBLE PRECISION, speed DOUBLE PRECISION, heading DOUBLE PRECISION);
    CREATE INDEX IF NOT EXISTS track_points_day_idx ON track_points (recorded_at);
    ALTER TABLE track_points ADD COLUMN IF NOT EXISTS altitude DOUBLE PRECISION;
    ALTER TABLE track_points ADD COLUMN IF NOT EXISTS speed DOUBLE PRECISION;
    ALTER TABLE track_points ADD COLUMN IF NOT EXISTS heading DOUBLE PRECISION;
    CREATE TABLE IF NOT EXISTS music_libraries (
      id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
      access_hash TEXT UNIQUE NOT NULL,
      revision BIGINT NOT NULL DEFAULT 1,
      state JSONB NOT NULL CHECK (jsonb_typeof(state) = 'object'),
      updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
    );
    CREATE OR REPLACE VIEW music_library_songs AS
      SELECT DISTINCT ON (a.id, part->>'bvid') a.id AS library_id, part->>'bvid' AS video_id,
        COALESCE(part->>'videoTitle', part->>'title') AS title, part->>'artist' AS artist,
        a.state->'local_play_history_parts'->>(part->>'bvid') AS last_cid,
        a.state->'local_play_history'->>(part->>'bvid') AS last_played_epoch,
        COALESCE(a.state->'local_play_counts'->>(part->>'bvid'), '0') AS play_count,
        COALESCE((a.state->'local_liked_bvids') ? (part->>'bvid'), false) AS liked,
        (a.state->'local_play_seconds'->>(part->>'bvid'))::double precision AS play_seconds
      FROM music_libraries a CROSS JOIN LATERAL jsonb_array_elements(a.state->'library') WITH ORDINALITY AS t(part, pos)
      ORDER BY a.id, part->>'bvid', pos;
    CREATE OR REPLACE VIEW music_library_playlists AS
      SELECT a.id AS library_id, p.key AS playlist_name, p.value AS tracks
      FROM music_libraries a CROSS JOIN LATERAL jsonb_each(a.state->'local_playlists') AS p;
    CREATE OR REPLACE FUNCTION music_bump_revision() RETURNS trigger LANGUAGE plpgsql AS $music$
    BEGIN
      NEW.revision := OLD.revision + 1;
      NEW.updated_at := now();
      RETURN NEW;
    END
    $music$;
    CREATE OR REPLACE TRIGGER music_library_revision BEFORE UPDATE ON music_libraries
      FOR EACH ROW EXECUTE FUNCTION music_bump_revision();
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

// Music credentials are independent of Bilibili. Only the digest is stored.
const musicFields = new Set([
  "local_play_counts", "local_play_seconds", "local_liked_bvids", "local_liked_titles", "local_liked_synced",
  "song_match_history", "local_bilibili_fav_bvids", "local_playlist_covers", "local_playlist_sort_keys",
  "local_playlists", "local_playlist_pins", "local_playlist_groups", "local_playlist_descriptions",
  "local_video_quality_qn", "local_cache_quota_mb", "local_audio_quality_id",
  "local_subtitle_lan", "local_download_quality_id", "local_cellular_quality_id", "local_repeat_mode",
  "local_shuffle_on", "local_volume", "local_volume_muted", "local_precache_wifi_only",
  "local_smart_downloads_enabled", "local_cache_list_sort", "local_cache_list_query", "local_search_face_term",
  "local_crossfade_seconds", "local_data_saver_on",
  "local_video_playback_on", "local_lyric_scale", "local_track_video_modes", "local_color_scheme",
  "local_queue_snapshot", "local_queue_cursor", "local_queue_origin", "local_play_history",
  "local_play_history_parts", "local_play_history_titles", "local_play_history_pics", "local_search_history",
  "local_radio_seed_title", "local_lyrics_translation_on", "loudness_normalization_on",
  "loudness_target_lufs", "skip_silence_on", "route_resume_auto_play", "network_resume_auto_play",
  "haptics_on", "download_notify_on", "historyBucket", "collapsedPlaylistGroups",
  "playlistGroupOrder", "playlistPageOrder", "playlistViewModeIsGrid",
  "library", "cover_images",
  "local_loudness_lufs", "local_silence_windows", "local_lyrics_text", "local_lyrics_payload",
]);
const musicLimit = 8 * 1024 * 1024;
async function sessionDigest(token) {
  const bytes = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(token));
  return Array.from(new Uint8Array(bytes), b => b.toString(16).padStart(2, "0")).join("");
}

async function musicLibrary(request, sql, env) {
  const match = /^Bearer ([a-f0-9]{64})$/.exec(request.headers.get("Authorization") || "");
  if (!match) return json({ error: "unauthorized" }, 401);
  const hash = await sessionDigest(match[1]);
  await ensureSchema(sql);
  if (request.method === "GET") {
    const [row] = await sql`SELECT revision, state FROM music_libraries WHERE access_hash = ${hash}`;
    return Response.json({ revision: Number(row?.revision ?? 0), state: row?.state ?? {} },
      { headers: { "Cache-Control": "private, no-store" } });
  }
  if (request.method !== "PUT") return json({ error: "method" }, 405);
  if (Number(request.headers.get("content-length")) > musicLimit) return json({ error: "size" }, 413);
  const raw = await request.text();
  if (new TextEncoder().encode(raw).length > musicLimit) return json({ error: "size" }, 413);
  let body;
  try { body = JSON.parse(raw); } catch { return json({ error: "invalid" }, 400); }
  const revision = body?.revision, state = body?.state;
  if (!Number.isSafeInteger(revision) || revision < 0 || !state || typeof state !== "object"
      || Array.isArray(state) || Object.keys(state).some(key => !musicFields.has(key))
      || !Array.isArray(state.library)) return json({ error: "invalid" }, 400);
  for (const key of ["local_liked_bvids", "local_bilibili_fav_bvids"]) {
    if (key in state && !Array.isArray(state[key])) return json({ error: "invalid" }, 400);
  }
  for (const key of ["local_playlists", "local_play_counts", "local_play_seconds", "local_play_history"]) {
    if (key in state && (!state[key] || typeof state[key] !== "object" || Array.isArray(state[key]))) {
      return json({ error: "invalid" }, 400);
    }
  }
  const queue = state.local_queue_snapshot;
  if (("local_queue_snapshot" in state && (!Array.isArray(queue?.tracks) || !Number.isSafeInteger(queue.index)))
      || ("local_queue_cursor" in state && !Number.isSafeInteger(state.local_queue_cursor?.index))
      || Object.values(state.local_play_counts ?? {}).some(n => !Number.isSafeInteger(n) || n < 0)
      || Object.values(state.local_play_seconds ?? {}).some(n => !Number.isFinite(n) || n < 0 || n > Number.MAX_SAFE_INTEGER)
      || Object.values(state.local_play_history ?? {}).some(n => !Number.isFinite(n) || Math.abs(n) > 253402300799)) {
    return json({ error: "invalid" }, 400);
  }
  if (revision === 0) {
    const { success } = await env.MUSIC_CREATION_LIMIT.limit({ key: request.headers.get("CF-Connecting-IP") || "unknown" });
    if (!success) return json({ error: "rate_limit" }, 429);
  }
  const data = JSON.stringify(state);
  // A stale device must read and reconcile, never overwrite a newer snapshot.
  const rows = revision === 0
    ? await sql`INSERT INTO music_libraries(access_hash, state) VALUES (${hash}, ${data}::jsonb)
        ON CONFLICT DO NOTHING RETURNING revision`
    : await sql`UPDATE music_libraries SET state = ${data}::jsonb
        WHERE access_hash = ${hash} AND revision = ${revision} RETURNING revision`;
  if (!rows.length) return json({ error: "conflict" }, 409);
  return json({ revision: Number(rows[0].revision) });
}

// 复用机主短信服务的实现和云端密钥。不同应用使用独立的验证状态和会话。
const selfAuthenticated = new Set([
  "/api/music/state", "/api/music/session", "/api/music/device-plays", "/api/cos-clean"
]);
const trackPaths = new Set(["/api/tracks", "/api/tracks/days", "/api/tracks/atlas"]);
const journalMediaPath = /^\/api\/journal\/media\/([a-f0-9]{64}\.(?:jpg|jpeg|png|webp|mp4))$/;

// 发布工具直传 COS。仅允许签发 journal/ 下单个内容寻址对象的短期地址。
async function journalMedia(request, env, path) {
  const match = journalMediaPath.exec(path);
  if (!match) return json({ error: "invalid media key" }, 400);
  const key = "journal/" + match[1];
  if (request.method === "POST") {
    if (!env.JOURNAL_PUBLISH_TOKEN || request.headers.get("Authorization") !== "Bearer " + env.JOURNAL_PUBLISH_TOKEN) {
      return json({ error: "publisher required" }, 403);
    }
    const { host, authorization } = await cosAuthorization(env, "put", "/" + key, 900);
    return json({ upload: `https://${host}/${key}?${authorization}`, url: await cosSignedUrl(env, key, 900) });
  }
  if (request.method !== "GET") return json({ error: "method not allowed" }, 405);
  if (request.headers.get("X-Owner-App") !== "journal") return json({ error: "journal required" }, 403);
  const blocked = await requireOwner(request, env, path);
  if (blocked) return blocked;
  return json({ url: await cosSignedUrl(env, key, 900) });
}

async function requireOwner(request, env, path) {
  const client = request.headers.get("X-Owner-App") || "food";
  const loginPath = ["/auth/send", "/auth/verify", "/auth/logout"].includes(path);
  if (client !== "food" && client !== "journal") return json({ error: "未知应用" }, 400);
  if (client === "journal" && !loginPath && !trackPaths.has(path) && !journalMediaPath.test(path)) return json({ error: "无访问权限" }, 403);
  if (loginPath && request.method !== "POST") return json({ error: "仅支持 POST" }, 405);
  const auth = request.headers.get("Authorization") || "";
  if (!loginPath && !/^Bearer [a-f0-9]{64}$/.test(auth)) return json({ error: "请先登录" }, 401);
  if (!env.OWNER_LOGIN) return json({ error: "登录服务不可用" }, 503);
  try {
    const binding = env.OWNER_LOGIN;
    const login = binding.get(binding.idFromName("myfood/v1/" + client));
    if (loginPath) return await login.fetch(request);
    const session = await login.fetch("https://owner/session", { headers: { Authorization: auth } });
    if (session.status === 401) return json({ error: "登录已失效，请重新登录" }, 401);
    if (session.status !== 200 || (await session.json()).ok !== true) throw new Error();
    return null;
  } catch {
    return json({ error: "登录服务不可用" }, 503);
  }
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
      if (path.startsWith("/api/journal/media/")) return await journalMedia(request, env, path);
      if (path === "/api/config") {
        return json({ food_sync: 1, pagination: CONFIG.pagination, image: CONFIG.image, tracking: CONFIG.tracking, flavor_scale: CONFIG.flavor_scale, preferences: CONFIG.preferences, flavors: CONFIG.flavors, freshness: CONFIG.freshness, nutritionFlags: CONFIG.nutritionFlags });
      }
      if (path === "/api/version") {
        return json(await latestRelease(env));
      }
      // Older app builds can launch with their cached library and clear their old reporting queue.
      if (path === "/api/music/tracks" && request.method === "GET") return json({ items: [], total: 0 });
      if (path === "/api/music/plays" && request.method === "POST") return json({ retired: true });

      if (!selfAuthenticated.has(path)) {
        const blocked = await requireOwner(request, env, path);
        if (blocked) return blocked;
      }
      if (typeof env.DATABASE_URL !== "string" || !env.DATABASE_URL) throw new Error("DATABASE_URL missing");
      const sql = neon(env.DATABASE_URL);
      if (path === "/api/music/session") return json({ error: "upgrade_required" }, 410);
      if (path === "/api/music/state") {
        try { return await musicLibrary(request, sql, env); }
        catch { return json({ error: "music_storage_unavailable" }, 503); }
      }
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
      const originView = request.headers.get("X-Food-View") === "origin";
      if (path === "/api/food-sync" && request.method === "GET") {
        return await foodSync(sql, env, url.searchParams, originView);
      }
      if (path === "/api/foods" && request.method === "GET") {
        const paging = pagination(url.searchParams, CONFIG.pagination.page_size, CONFIG.pagination.max_page_size);
        if (!paging) return json({ error: "invalid pagination" }, 400);
        const search = (url.searchParams.get("search") || "").trim();
        const category = (url.searchParams.get("category") || "").trim();
        const today = url.searchParams.get("today") === "1";
        await ensureSchema(sql);
        const params = [];
        const filters = [];
        let from = "FROM foods";
        if (search) {
          // 每个不同的词只计一次，即使它出现在多个字段或多种原料中。
          const terms = [...new Set(search.toLowerCase().split(/\s+/))];
          params.push(JSON.stringify(terms.map(containsPattern)));
          from += ` JOIN LATERAL (
            SELECT COUNT(*) AS hits FROM jsonb_array_elements_text($1::jsonb) AS terms(pattern)
            WHERE name ILIKE pattern OR brand_name ILIKE pattern OR origin_country ILIKE pattern
              OR manufacturer ILIKE pattern OR companions ILIKE pattern OR EXISTS (
                SELECT 1 FROM jsonb_array_elements(ingredients::jsonb) AS ing
                WHERE (CASE WHEN jsonb_typeof(ing) = 'string' THEN ing #>> '{}' ELSE ing->>'name' END) ILIKE pattern
              )
          ) AS score ON score.hits > 0`;
        }
        if (category) {
          params.push(category);
          filters.push(`categories::jsonb ?| ARRAY(SELECT name FROM categories WHERE parentcategories = $${params.length})`);
        }
        const lastModified = "(modify_at::jsonb->>(jsonb_array_length(modify_at::jsonb)-1))";
        if (today) filters.push(`${lastModified} = to_char(now(), 'YYYY-MM-DD')`);
        const base = filters.length ? `${from} WHERE ${filters.join(" AND ")}` : from;
        const order = (search ? "score.hits DESC, " : "") + `${lastModified} DESC, id DESC`;
        const result = await queryPage(sql, { columns: FOOD_COLUMNS, base, order, params, paging });
        const items = await Promise.all(result.items.map(row => foodFromRow(env, row, originView)));
        return json({ items, total: result.total });
      }
      if (path.startsWith("/api/foods/") && request.method === "GET") {
        const id = Number(path.split("/").pop());
        if (!Number.isInteger(id) || id < 1) return json({ error: "invalid id" }, 400);
        await ensureSchema(sql);
        const rows = await sql.query(`SELECT ${FOOD_COLUMNS} FROM foods WHERE id = $1`, [id]);
        if (!rows.length) return json({ error: "not found" }, 404);
        return json(await foodFromRow(env, rows[0], originView));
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
        const categories = new Map();
        let processed = 0;
        for (const item of items) {
          const name = item.name.trim();
          if (!name) continue;
          categories.set(name, { name, parentcategories: (item.parentcategories || "").trim() });
          processed++;
        }
        if (categories.size) {
          await sql`INSERT INTO categories (name, parentcategories)
            SELECT name, parentcategories FROM jsonb_to_recordset(${JSON.stringify([...categories.values()])}::jsonb)
              AS batch(name text, parentcategories text)
            ON CONFLICT (name) DO UPDATE SET parentcategories = EXCLUDED.parentcategories`;
        }
        return json({ processed });
      }
      if (path === "/api/ingredients" && request.method === "GET") {
        const search = (url.searchParams.get("search") || "").trim();
        const pageSize = CONFIG.pagination.ingredient_page_size;
        const paging = pagination(url.searchParams, pageSize, pageSize);
        if (!paging) return json({ error: "invalid pagination" }, 400);
        await ensureSchema(sql);
        const base = search ? "FROM ingredients WHERE name ILIKE $1" : "FROM ingredients";
        const params = search ? [containsPattern(search)] : [];
        const result = await queryPage(sql, { columns: "id, name", base, order: "id", params, paging });
        return json({ ...result, page: paging.page, limit: paging.limit });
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
        if (!validFoodText(item, true)) return json({ error: "invalid text field" }, 400);
        if (item.categories === undefined) item.categories = [];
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
        if (!validFoodText(f, false)) return json({ error: "invalid text field" }, 400);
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
        const purchaseOnly = item.record_purchase === true && item.fields && !Object.keys(f).length;
        if (!columnValues.length && !purchaseOnly) return json({ error: "fields required" }, 400);
        const assignments = columnValues.map((column, index) => column[0] + " = $" + (index + 2)).join(", ");
        // 仅保存排序时不追加 modify_at：调排名不算复购
        const rankOnly = columnValues.length === 1 && columnValues[0][0] === "category_rank";
        const modifyAtSql = rankOnly ? "" : "modify_at = (SELECT CASE WHEN modify_at::jsonb ? to_char(now(), 'YYYY-MM-DD') THEN modify_at ELSE (modify_at::jsonb || to_jsonb(to_char(now(), 'YYYY-MM-DD')))::text END)";
        const queryText = "UPDATE foods SET " + [assignments, modifyAtSql].filter(Boolean).join(", ") + " WHERE id = $1 RETURNING id";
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
          if ([p.lat, p.lng, p.ts].some(v => typeof v !== "number" && !(typeof v === "string" && v.trim()))) return json({ error: "invalid point" }, 400);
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
      if (path === "/api/tracks/atlas" && request.method === "GET") {
        if (request.headers.get("X-Owner-App") !== "journal") return json({ error: "journal required" }, 403);
        // 以入库 ID 分页，补传的旧日期也能增量拉取。客户端按记录时间排序。
        const after = Number(url.searchParams.get("after") ?? 0);
        const limit = Number(url.searchParams.get("limit") ?? 10000);
        if (!Number.isSafeInteger(after) || after < 0 || !Number.isInteger(limit) || limit < 1 || limit > 10000) {
          return json({ error: "invalid page" }, 400);
        }
        await ensureSchema(sql);
        const rows = await sql`SELECT id, (EXTRACT(EPOCH FROM recorded_at) * 1000)::double precision AS ts, lat, lng
          FROM track_points WHERE id > ${after} ORDER BY id LIMIT ${limit + 1}`;
        return json({
          points: rows.slice(0, limit).map(p => [Number(p.id), p.ts, p.lat, p.lng]),
          hasMore: rows.length > limit
        });
      }
      if (path === "/api/tracks" && request.method === "GET") {
        const day = url.searchParams.get("day");
        if (!validDay(day)) return json({ error: "day required (YYYY-MM-DD)" }, 400);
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
