// MyFood Cloudflare Worker - API gateway
import { neon } from "@neondatabase/serverless";
import { createHash } from "node:crypto";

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
};

const PREFERENCE_VALUES = new Set(Object.values(CONFIG.preferences).map(item => item.value));
const FRESHNESS_VALUES = new Set([...CONFIG.freshness, ""]);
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

// B 站搜索/详情代理的共用上游设施。搜索端点(search/type)有双重风控:
// 必须 wbi 签名(w_rid=md5(有序query+mixin_key))且携带 buvid3/buvid4 cookie,
// 缺任一都回 HTTP 412。buvid 由 x/frontend/finger/spi 免登录发放,wbi 密钥由
// x/web-interface/nav 免登录发放(mixin_key 是 img_key+sub_key 按固定置换表
// 重排后截 32 位,密钥每日轮换,缓存 1 小时)。MD5 用 node:crypto(worker 开了
// nodejs_compat)。UA 用浏览器串——未知 UA 会被 B 站 API 拒绝(见 781/412 门禁)。
const BILIBILI_UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36";
const WBI_TAB = [46,47,18,2,53,8,23,32,15,50,10,31,58,3,45,35,27,43,5,49,33,9,42,19,29,28,14,39,12,38,41,13,37,48,7,16,24,55,40,61,26,17,0,1,60,51,30,4,63,52,59,56,62,34,54,22,6,57,20,11,25,21,44,36];
let buvidCache = { at: 0, cookie: "" };
let wbiCache = { at: 0, mixin: "" };

async function bilibiliJson(url, cookie) {
  const response = await fetch(url, { headers: { "User-Agent": BILIBILI_UA, Referer: "https://www.bilibili.com/", Origin: "https://www.bilibili.com", ...(cookie ? { Cookie: cookie } : {}) } });
  if (!response.ok) throw new Error(`bilibili ${response.status}`);
  const payload = await response.json();
  if (payload?.code !== 0) throw new Error(`bilibili code ${payload?.code}`);
  return payload.data;
}

async function buvidCookie() {
  const now = Date.now();
  if (buvidCache.cookie && now - buvidCache.at < 24 * 60 * 60 * 1000) return buvidCache.cookie;
  const data = await bilibiliJson("https://api.bilibili.com/x/frontend/finger/spi");
  const b3 = data?.b_3, b4 = data?.b_4;
  if (typeof b3 !== "string" || !b3) throw new Error("bilibili spi unavailable");
  buvidCache = { at: now, cookie: `buvid3=${b3}; buvid4=${b4}` };
  return buvidCache.cookie;
}

async function wbiMixin() {
  const now = Date.now();
  if (wbiCache.mixin && now - wbiCache.at < 60 * 60 * 1000) return wbiCache.mixin;
  const data = await bilibiliJson("https://api.bilibili.com/x/web-interface/nav");
  const img = data?.wbi_img?.img_url, sub = data?.wbi_img?.sub_url;
  if (typeof img !== "string" || typeof sub !== "string") throw new Error("bilibili nav unavailable");
  const keys = (img.split("/").pop().split(".")[0] || "") + (sub.split("/").pop().split(".")[0] || "");
  // 注意是全表 64 位置换后取结果前 32 字符,不是置换表的前 32 项——表无序,
  // 两种写法会产生不同密钥导致 w_rid 校验失败。
  wbiCache = { at: now, mixin: WBI_TAB.map(i => keys[i]).join("").slice(0, 32) };
  return wbiCache.mixin;
}

// 搜索结果的 duration 是 "m:ss"(分钟不补零,可超 59,如 "118:8")或 "h:mm:ss"。
function parseVideoDuration(text) {
  const parts = String(text || "").split(":").map(n => Number.parseInt(n, 10));
  if (!parts.length || parts.some(Number.isNaN) || parts.length > 3) return null;
  return parts.reduce((acc, p) => acc * 60 + p, 0);
}

// 封面是协议相对路径 "//i0.hdslb.com/..."。
function httpsCover(pic) {
  if (typeof pic !== "string" || !pic) return "";
  return pic.startsWith("//") ? "https:" + pic : pic;
}

function stripHighlight(title) {
  return String(title || "").replace(/<\/?em[^>]*>/g, "");
}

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
    CREATE TABLE IF NOT EXISTS foods (id SERIAL PRIMARY KEY, name VARCHAR(255) NOT NULL, brand_name VARCHAR(255) NOT NULL DEFAULT '', price JSONB, categories TEXT NOT NULL DEFAULT '[]', ingredients TEXT NOT NULL, flavors TEXT NOT NULL, preference VARCHAR(32) NOT NULL, modify_at TEXT NOT NULL DEFAULT '[]', image_path VARCHAR(500) NOT NULL DEFAULT '', image_metadata TEXT NOT NULL DEFAULT '{}', client_key VARCHAR(64) NOT NULL DEFAULT '', comment TEXT NOT NULL DEFAULT '[]', worth_it VARCHAR(4) NOT NULL DEFAULT '', freshness VARCHAR(8) NOT NULL DEFAULT '', category_rank TEXT NOT NULL DEFAULT '{}', origin_country VARCHAR(255) NOT NULL DEFAULT '', manufacturer VARCHAR(255) NOT NULL DEFAULT '');
    ALTER TABLE foods ADD COLUMN IF NOT EXISTS freshness VARCHAR(8) NOT NULL DEFAULT '';
    ALTER TABLE foods ADD COLUMN IF NOT EXISTS origin_country VARCHAR(255) NOT NULL DEFAULT '';
    ALTER TABLE foods ADD COLUMN IF NOT EXISTS manufacturer VARCHAR(255) NOT NULL DEFAULT '';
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
CREATE TABLE IF NOT EXISTS music_tracks (id BIGSERIAL PRIMARY KEY, title TEXT NOT NULL, artist TEXT NOT NULL DEFAULT '', album TEXT NOT NULL DEFAULT '', bilibili_url TEXT NOT NULL, bvid TEXT NOT NULL UNIQUE, page INTEGER NOT NULL DEFAULT 1, cid BIGINT, cover_url TEXT NOT NULL DEFAULT '', audio_url TEXT NOT NULL DEFAULT '', video_url TEXT NOT NULL DEFAULT '', lyrics_url TEXT NOT NULL DEFAULT '', subtitle_url TEXT NOT NULL DEFAULT '', lyrics_text TEXT NOT NULL DEFAULT '', duration_seconds INTEGER, version TEXT NOT NULL DEFAULT 'mv');
    -- Schema housekeeping for installs created before the version tag existed:
    -- version marks the release form (cover=翻唱, live=现场版, remix=DJ/重制版, mv=官方MV);
    -- created_at/updated_at were never read and are dropped.
    ALTER TABLE music_tracks ADD COLUMN IF NOT EXISTS play_count INTEGER NOT NULL DEFAULT 0;
    ALTER TABLE music_tracks ADD COLUMN IF NOT EXISTS version TEXT NOT NULL DEFAULT 'mv';
    ALTER TABLE music_tracks DROP COLUMN IF EXISTS created_at;
    ALTER TABLE music_tracks DROP COLUMN IF EXISTS updated_at;
    -- Backfill for manually added rows that missed the seed (e.g. the DJ
    -- sample): a DJ/remix title on an unclassified mv row is a remix.
    UPDATE music_tracks SET version = 'remix' WHERE version = 'mv' AND (title ILIKE '%remix%' OR title ILIKE '%dj%');
    -- Seed: the full catalog of one uploader, fetched by youtube-music-ios
    -- tests/fetch_space_catalog.py, plus manually added tracks (upserts keep
    -- cold-start replays idempotent).
    INSERT INTO music_tracks (title, artist, album, bilibili_url, bvid, cid, cover_url, subtitle_url, lyrics_text, duration_seconds, version) VALUES
    ('Xin Đừng Lòng Vòng', 'Ngô Lan Hương', '', 'https://www.bilibili.com/video/BV11113zgENH', 'BV11113zgENH', 44024401116, 'http://i1.hdslb.com/bfs/archive/90fc649017cfd60aa3481dc4580500f52c6ec952.png', 'https://api.bilibili.com/x/player/v2?bvid=BV11113zgENH&cid=44024401116', '', 198, 'live'),
    ('Hãy Trao Cho Anh', 'Ngô Lan Hương', '', 'https://www.bilibili.com/video/BV1pP1uzhEZC', 'BV1pP1uzhEZC', 44007296372, 'http://i2.hdslb.com/bfs/archive/d5e9e183ba61084d562b31d999d021bac47c3819.png', 'https://api.bilibili.com/x/player/v2?bvid=BV1pP1uzhEZC&cid=44007296372', '', 227, 'cover'),
    ('Anh Là Ngoại Lệ Của Em', 'Phương Ly', '', 'https://www.bilibili.com/video/BV1dJ1uzJEvf', 'BV1dJ1uzJEvf', 43999694279, 'http://i1.hdslb.com/bfs/archive/96ec541affa7e07aa391933ba00884f70fa20996.png', 'https://api.bilibili.com/x/player/v2?bvid=BV1dJ1uzJEvf&cid=43999694279', '', 219, 'mv'),
    ('Thủy Chung', 'Mochiii × TRUNG NGON', '', 'https://www.bilibili.com/video/BV1Po1KztEo4', 'BV1Po1KztEo4', 43996022283, 'http://i2.hdslb.com/bfs/archive/0f99ab35c4eb76223eac0b48150ca7f247ce6ea0.png', 'https://api.bilibili.com/x/player/v2?bvid=BV1Po1KztEo4&cid=43996022283', '', 266, 'cover'),
    ('Em Ơi Lên Phố', 'Ngô Lan Hương', '', 'https://www.bilibili.com/video/BV1dU1AzKE6N', 'BV1dU1AzKE6N', 43984094419, 'http://i1.hdslb.com/bfs/archive/4f189bedd691533a66419b867dcdfa73e7714ad6.png', 'https://api.bilibili.com/x/player/v2?bvid=BV1dU1AzKE6N&cid=43984094419', '', 221, 'cover'),
    ('Chân Ái', 'Ngô Lan Hương', '', 'https://www.bilibili.com/video/BV1KD1Pz9Eco', 'BV1KD1Pz9Eco', 43981275728, 'http://i0.hdslb.com/bfs/archive/2a1ae38671e56e67245b1201a12eba4f529d8640.png', 'https://api.bilibili.com/x/player/v2?bvid=BV1KD1Pz9Eco&cid=43981275728', '', 250, 'cover'),
    ('Em Mây', 'Hạnh Sino', '', 'https://www.bilibili.com/video/BV12p1czLEq1', 'BV12p1czLEq1', 43893196312, 'http://i1.hdslb.com/bfs/archive/706f3dab35ce8c38f7dcc8f21f56c302c3b623fd.png', 'https://api.bilibili.com/x/player/v2?bvid=BV12p1czLEq1&cid=43893196312', '', 417, 'mv'),
    ('Cảm Ơn Em Đã Đến', 'Quang Hùng MasterD', '', 'https://www.bilibili.com/video/BV1NHyfzuE6t', 'BV1NHyfzuE6t', 43886380732, 'http://i2.hdslb.com/bfs/archive/73160e72c0ff6997cc501ab2f144a080bd10527c.png', 'https://api.bilibili.com/x/player/v2?bvid=BV1NHyfzuE6t&cid=43886380732', '', 297, 'mv'),
    ('Có Công Mài "Sắc"', 'Ngô Lan Hương', '', 'https://www.bilibili.com/video/BV1CsyfzKE6q', 'BV1CsyfzKE6q', 43885726399, 'http://i0.hdslb.com/bfs/archive/fbabc3b65661350163eea7a2a7b5060a0475e00e.png', 'https://api.bilibili.com/x/player/v2?bvid=BV1CsyfzKE6q&cid=43885726399', '', 217, 'live'),
    ('BẠN ĐỜI', 'KARIK ft. GDUCKY', '', 'https://www.bilibili.com/video/BV1m5yozNEgb', 'BV1m5yozNEgb', 43880875138, 'http://i2.hdslb.com/bfs/archive/d71d969e649a6617a66de35e3dd126759d8c553c.png', 'https://api.bilibili.com/x/player/v2?bvid=BV1m5yozNEgb&cid=43880875138', '', 319, 'mv'),
    ('Dễ Đến Dễ Đi', 'Quang Hùng MasterD', '', 'https://www.bilibili.com/video/BV1nTyZzfERg', 'BV1nTyZzfERg', 43877535062, 'http://i2.hdslb.com/bfs/archive/cb185cc379a82ea6371f8ec8a75cfd4eb083539c.png', 'https://api.bilibili.com/x/player/v2?bvid=BV1nTyZzfERg&cid=43877535062', '', 224, 'remix'),
    ('Thủy Chung', 'Thương Võ', '', 'https://www.bilibili.com/video/BV1YsyZz7E3J', 'BV1YsyZz7E3J', 43874977156, 'http://i1.hdslb.com/bfs/archive/f550b1c43a03e8151109abcdd701d7f4552cb043.png', 'https://api.bilibili.com/x/player/v2?bvid=BV1YsyZz7E3J&cid=43874977156', '', 263, 'cover'),
    ('Có Công Mài Sắc', 'Ngô Lan Hương', '', 'https://www.bilibili.com/video/BV1rAydz9ELM', 'BV1rAydz9ELM', 43872947187, 'http://i2.hdslb.com/bfs/archive/55c3714b482333323d44a8bd9655c6a1137969db.png', 'https://api.bilibili.com/x/player/v2?bvid=BV1rAydz9ELM&cid=43872947187', '', 173, 'remix'),
    ('Có Công Mài "Sắc"', 'Ngô Lan Hương', '', 'https://www.bilibili.com/video/BV1XayDzbEWe', 'BV1XayDzbEWe', 43863574555, 'http://i0.hdslb.com/bfs/archive/68c7bb2ef9f72fe6fcdf02620a8737ce85a696dd.png', 'https://api.bilibili.com/x/player/v2?bvid=BV1XayDzbEWe&cid=43863574555', '', 152, 'remix'),
    ('Cà Phê', 'MIN', '', 'https://www.bilibili.com/video/BV1jUyJz7EzK', 'BV1jUyJz7EzK', 43846074514, 'http://i2.hdslb.com/bfs/archive/134fbc64cb591c7a060efcd653e3bca4a9078549.png', 'https://api.bilibili.com/x/player/v2?bvid=BV1jUyJz7EzK&cid=43846074514', '', 214, 'mv'),
    ('Lamkawiah', 'Henz X Juan angtea', '', 'https://www.bilibili.com/video/BV1NhyJzfEMg', 'BV1NhyJzfEMg', 43870587465, 'http://i2.hdslb.com/bfs/archive/9d060bfa3dcece4bff133c8531f1dcde790563a7.png', 'https://api.bilibili.com/x/player/v2?bvid=BV1NhyJzfEMg&cid=43870587465', '', 236, 'mv'),
    ('Zung Zẳng Zung Zẻ', 'Cheng ft. Han Sara', '', 'https://www.bilibili.com/video/BV1XyyVzRE5Q', 'BV1XyyVzRE5Q', 43870455358, 'http://i1.hdslb.com/bfs/archive/e06950be7ff0ffcecff381b7c7f8a1d528d2b50f.png', 'https://api.bilibili.com/x/player/v2?bvid=BV1XyyVzRE5Q&cid=43870455358', '', 155, 'live'),
    ('Phương Ly Live at VFest', 'Phương Ly', '', 'https://www.bilibili.com/video/BV1AcyGzTEfw', 'BV1AcyGzTEfw', 43870259715, 'http://i1.hdslb.com/bfs/archive/3824ca4fe82115b3b73f8d2d561ae1f7cad3a0df.png', 'https://api.bilibili.com/x/player/v2?bvid=BV1AcyGzTEfw&cid=43870259715', '', 808, 'live'),
    ('Thị Mầu', 'Hòa Minzy × Masew', '', 'https://www.bilibili.com/video/BV196y3zSEFG', 'BV196y3zSEFG', 43869209690, 'http://i2.hdslb.com/bfs/archive/17e1e06927e5b5fe626fdd1dad5ea2d8face7dca.png', 'https://api.bilibili.com/x/player/v2?bvid=BV196y3zSEFG&cid=43869209690', '', 280, 'live'),
    ('Vì Yêu Cứ Đâm Đầu', 'MIN × Đen Vâu × JustaTee', '', 'https://www.bilibili.com/video/BV1CeyhzxEyK', 'BV1CeyhzxEyK', 43887757795, 'http://i2.hdslb.com/bfs/archive/e3b9929b320fe8b04c2f5e0d5f5a60cff4b088f8.png', 'https://api.bilibili.com/x/player/v2?bvid=BV1CeyhzxEyK&cid=43887757795', '', 242, 'mv'),
    ('Trên Tình Bạn Dưới Tình Yêu', 'MIN', '', 'https://www.bilibili.com/video/BV1PLyazbEEi', 'BV1PLyazbEEi', 43795022249, 'http://i1.hdslb.com/bfs/archive/2af31ddbd0b44c4e8497f7b2c41e90322cf750d9.png', 'https://api.bilibili.com/x/player/v2?bvid=BV1PLyazbEEi&cid=43795022249', '', 294, 'mv'),
    ('Đừng Yêu Nữa, Em Mệt Rồi', 'MIN', '', 'https://www.bilibili.com/video/BV16pyazXEVN', 'BV16pyazXEVN', 43792142200, 'http://i0.hdslb.com/bfs/archive/66736b563a03ba1a8121fe6c60015e783e61a23e.png', 'https://api.bilibili.com/x/player/v2?bvid=BV16pyazXEVN&cid=43792142200', '', 296, 'mv'),
    ('Tội Nghiệp Lắm Em', 'Hương Ly', '', 'https://www.bilibili.com/video/BV1ocsv6dEgL', 'BV1ocsv6dEgL', 43749870884, 'http://i0.hdslb.com/bfs/archive/79345f2cf85dec61710d6e69fd1e6e68dfa0e0b0.png', 'https://api.bilibili.com/x/player/v2?bvid=BV1ocsv6dEgL&cid=43749870884', '', 252, 'cover'),
    ('Kẻ Cắp + Để Mị + See Tình (V Concert 现场全舞台)', 'Hoàng Thùy Linh', '', 'https://www.bilibili.com/video/BV1sys36uEb2', 'BV1sys36uEb2', 43867965451, 'http://i0.hdslb.com/bfs/archive/5d9d200e16e0fb5255f9d3906e0a1d5c73559a12.png', 'https://api.bilibili.com/x/player/v2?bvid=BV1sys36uEb2&cid=43867965451', '', 975, 'live'),
    ('Em Đã Biết', 'SUNI Hạ Linh ft. R.Tee', '', 'https://www.bilibili.com/video/BV1QgsG6nEat', 'BV1QgsG6nEat', 43676602012, 'http://i1.hdslb.com/bfs/archive/9a2e72c8d80085fd8eacab3b1ea25937773d8659.png', 'https://api.bilibili.com/x/player/v2?bvid=BV1QgsG6nEat&cid=43676602012', '', 265, 'mv'),
    ('Ngỏ Lời', 'SUNI Hạ Linh', '', 'https://www.bilibili.com/video/BV1ujsG67Eg5', 'BV1ujsG67Eg5', 43694686592, 'http://i2.hdslb.com/bfs/archive/95a1a4406d9dd5b7dad24c2072d909518666deaf.png', 'https://api.bilibili.com/x/player/v2?bvid=BV1ujsG67Eg5&cid=43694686592', '', 240, 'mv'),
    ('Ai Đưa Em Về', 'TIA ft. Lê Thiện Hiếu', '', 'https://www.bilibili.com/video/BV1FvsG6NEET', 'BV1FvsG6NEET', 43661590896, 'http://i1.hdslb.com/bfs/archive/5a1bc70306990992971d3047fcf1a3f09f37201e.png', 'https://api.bilibili.com/x/player/v2?bvid=BV1FvsG6NEET&cid=43661590896', '', 264, 'mv'),
    ('Nhân Sinh Quán', 'Út Nhị', '', 'https://www.bilibili.com/video/BV1K4Wh6bEqJ', 'BV1K4Wh6bEqJ', 43669913601, 'http://i0.hdslb.com/bfs/archive/8ca40378f328b95945aef3077fafd3e559e0ff64.png', 'https://api.bilibili.com/x/player/v2?bvid=BV1K4Wh6bEqJ&cid=43669913601', '', 267, 'cover'),
    ('Kìa Tết Đang Sang', 'Như Bee ft. Sinike', '', 'https://www.bilibili.com/video/BV1oCWh62E9Q', 'BV1oCWh62E9Q', 43850927478, 'http://i0.hdslb.com/bfs/archive/fda8d0a9ac42d9409032e3032c32135571c7fd3c.png', 'https://api.bilibili.com/x/player/v2?bvid=BV1oCWh62E9Q&cid=43850927478', '', 202, 'mv'),
    ('Chân Ái', 'Orange ft. Khói × Châu Đăng Khoa', '', 'https://www.bilibili.com/video/BV1P8Wh64EpB', 'BV1P8Wh64EpB', 43867308481, 'http://i1.hdslb.com/bfs/archive/b02dc4f1ef96dac008b4880aaa1eedcd7799999b.png', 'https://api.bilibili.com/x/player/v2?bvid=BV1P8Wh64EpB&cid=43867308481', '', 433, 'mv'),
    ('Hãy Trao Cho Anh', 'Sơn Tùng M-TP ft. Snoop Dogg', '', 'https://www.bilibili.com/video/BV1CCWU66EkN', 'BV1CCWU66EkN', 43785652897, 'http://i1.hdslb.com/bfs/archive/40ad6ec9d6d9844dfa4d20bd8204ed86169b015c.png', 'https://api.bilibili.com/x/player/v2?bvid=BV1CCWU66EkN&cid=43785652897', '', 263, 'mv'),
    ('Chờ Bao Lâu', 'Út Nhị Mino × Hào JK', '', 'https://www.bilibili.com/video/BV1UaW26gEwu', 'BV1UaW26gEwu', 43624825800, 'http://i0.hdslb.com/bfs/archive/3ff8bc66c2f08f1f603f95ee8040962c05b7ee49.png', 'https://api.bilibili.com/x/player/v2?bvid=BV1UaW26gEwu&cid=43624825800', '', 193, 'mv'),
    ('Vì Mẹ Anh Bắt Chia Tay', 'Miu Lê × Karik', '', 'https://www.bilibili.com/video/BV145Wm6rEpy', 'BV145Wm6rEpy', 43856563371, 'http://i0.hdslb.com/bfs/archive/268d1aa24302849f035d7fa3b68f100486f1c31e.png', 'https://api.bilibili.com/x/player/v2?bvid=BV145Wm6rEpy&cid=43856563371', '', 270, 'mv'),
    ('Zung Zẳng Zung Zẻ', 'Cheng ft. Han Sara', '', 'https://www.bilibili.com/video/BV1LJW56FEsj', 'BV1LJW56FEsj', 43513220555, 'http://i1.hdslb.com/bfs/archive/417a9db71d916a0432282c31adacbfae4ca5957b.png', 'https://api.bilibili.com/x/player/v2?bvid=BV1LJW56FEsj&cid=43513220555', '', 168, 'mv'),
    ('Duyên Mình Lỡ', 'Hương Tràm', '', 'https://www.bilibili.com/video/BV17nW86yEkn', 'BV17nW86yEkn', 43642127282, 'http://i0.hdslb.com/bfs/archive/7dff05c0fc89de32c467f3af5fc2d5908182c792.png', 'https://api.bilibili.com/x/player/v2?bvid=BV17nW86yEkn&cid=43642127282', '', 316, 'mv'),
    ('Vũ Trụ Có Anh', 'Phương Mỹ Chi', '', 'https://www.bilibili.com/video/BV1XbWt68Esp', 'BV1XbWt68Esp', 43668342536, 'http://i0.hdslb.com/bfs/archive/d46c40bfd6132f24006af45eaf30917b3bbeb6c5.png', 'https://api.bilibili.com/x/player/v2?bvid=BV1XbWt68Esp&cid=43668342536', '', 279, 'mv'),
    ('Ghen', 'MIN × ERIK × Khắc Hưng', '', 'https://www.bilibili.com/video/BV1JRWt6kEpN', 'BV1JRWt6kEpN', 43696982710, 'http://i2.hdslb.com/bfs/archive/0bffca96cbbc9f8a2137ec2605e9c5a5b5cff8b0.png', 'https://api.bilibili.com/x/player/v2?bvid=BV1JRWt6kEpN&cid=43696982710', '', 321, 'mv'),
    ('Nụ Cười Xuân', 'Hương Ly', '', 'https://www.bilibili.com/video/BV1jcWb6BE86', 'BV1jcWb6BE86', 43663952477, 'http://i2.hdslb.com/bfs/archive/9f7af0e6a6ba2a4b65a9940e9df4cfdba646c6be.png', 'https://api.bilibili.com/x/player/v2?bvid=BV1jcWb6BE86&cid=43663952477', '', 215, 'mv'),
    ('Em Ơi Lên Phố', 'Hương Ly', '', 'https://www.bilibili.com/video/BV1kyWx6rEd7', 'BV1kyWx6rEd7', 43458170303, 'http://i1.hdslb.com/bfs/archive/7dc4253b657eb1b1ba51660fe94a29ed6dd15c9b.png', 'https://api.bilibili.com/x/player/v2?bvid=BV1kyWx6rEd7&cid=43458170303', '', 234, 'cover'),
    ('Body Shaming', 'CHOCO', '', 'https://www.bilibili.com/video/BV1GPW46ZEqg', 'BV1GPW46ZEqg', 43664474926, 'http://i2.hdslb.com/bfs/archive/c065073877c14f3afa5d556928d91b5cfffb9d80.png', 'https://api.bilibili.com/x/player/v2?bvid=BV1GPW46ZEqg&cid=43664474926', '', 202, 'mv'),
    ('Lệ Lưu Ly', 'Vũ Phụng Tiên × DT Tập Rap', '', 'https://www.bilibili.com/video/BV1nn4E6dEEK', 'BV1nn4E6dEEK', 43631183303, 'http://i2.hdslb.com/bfs/archive/b69d5b72e29972e37d5680a7e7851341929805e9.png', 'https://api.bilibili.com/x/player/v2?bvid=BV1nn4E6dEEK&cid=43631183303', '', 226, 'mv'),
    ('Em Say Rồi', 'Thương Võ', '', 'https://www.bilibili.com/video/BV18v456fELJ', 'BV18v456fELJ', 43665720485, 'http://i1.hdslb.com/bfs/archive/4e65f75d88d0182018f5fa50b846a4ea9e1072e9.png', 'https://api.bilibili.com/x/player/v2?bvid=BV18v456fELJ&cid=43665720485', '', 291, 'mv'),
    ('Nắng Dưới Chân Mây', 'Nguyễn Hữu Kha', '', 'https://www.bilibili.com/video/BV1zD4Y6hEsv', 'BV1zD4Y6hEsv', 43663753728, 'http://i0.hdslb.com/bfs/archive/bc15849276240bc228ff28f3ceb589695f63810d.png', 'https://api.bilibili.com/x/player/v2?bvid=BV1zD4Y6hEsv&cid=43663753728', '', 254, 'mv'),
    ('Lò Vi Sóng', 'Quang Hùng MasterD', '', 'https://www.bilibili.com/video/BV1wq4b6REnH', 'BV1wq4b6REnH', 43788862647, 'http://i1.hdslb.com/bfs/archive/377ff3ac531fd40817f28e29c5b4587f7f2f43db.png', 'https://api.bilibili.com/x/player/v2?bvid=BV1wq4b6REnH&cid=43788862647', '', 237, 'live'),
    ('Hoa Bất Tử', 'Quang Hùng MasterD × BLACKBI', '', 'https://www.bilibili.com/video/BV1JW486pEJt', 'BV1JW486pEJt', 43665395542, 'http://i2.hdslb.com/bfs/archive/e73ada2c3477505929bc44011d0aba4f6c9b007c.png', 'https://api.bilibili.com/x/player/v2?bvid=BV1JW486pEJt&cid=43665395542', '', 320, 'mv'),
    ('Thả Anh Ra', 'Quang Hùng MasterD', '', 'https://www.bilibili.com/video/BV1sU4t6tEB2', 'BV1sU4t6tEB2', 43672734319, 'http://i2.hdslb.com/bfs/archive/e0ab9583b059464096c3b9077fd5589c033178a1.png', 'https://api.bilibili.com/x/player/v2?bvid=BV1sU4t6tEB2&cid=43672734319', '', 238, 'mv'),
    ('Có Công Mài Sắc', 'Ngô Lan Hương', '', 'https://www.bilibili.com/video/BV1gyxZ6UEA9', 'BV1gyxZ6UEA9', 43629415859, 'http://i0.hdslb.com/bfs/archive/7acd669b26eead571e9dc89bfff622331712f405.png', 'https://api.bilibili.com/x/player/v2?bvid=BV1gyxZ6UEA9&cid=43629415859', '', 230, 'mv'),
    ('Đã Có Anh (Gotcha)', 'Quang Hùng MasterD', '', 'https://www.bilibili.com/video/BV1JsxZ6aE8U', 'BV1JsxZ6aE8U', 43660345411, 'http://i2.hdslb.com/bfs/archive/b25907f0f2e5541d0b76e2ad0b10ec3bb2f495a6.png', 'https://api.bilibili.com/x/player/v2?bvid=BV1JsxZ6aE8U&cid=43660345411', '', 239, 'mv'),
    ('Xiêu Lòng', 'Dunghoangpham ft. Phúc Nam', '', 'https://www.bilibili.com/video/BV1cixR6tEb5', 'BV1cixR6tEb5', 43665196608, 'http://i0.hdslb.com/bfs/archive/d3eeea5c47264c462e0d2ad89a16e9facb062f20.png', 'https://api.bilibili.com/x/player/v2?bvid=BV1cixR6tEb5&cid=43665196608', '', 261, 'mv'),
    ('Thuỷ Triều', 'Quang Hùng MasterD', '', 'https://www.bilibili.com/video/BV1AL4T68Esg', 'BV1AL4T68Esg', 43752751239, 'http://i2.hdslb.com/bfs/archive/6cd4ba5280777ffdc1065ea4909d9b4e9133b92c.png', 'https://api.bilibili.com/x/player/v2?bvid=BV1AL4T68Esg&cid=43752751239', '', 187, 'mv'),
    ('Dễ Đến Dễ Đi', 'Quang Hùng MasterD', '', 'https://www.bilibili.com/video/BV1Z74A6rEyr', 'BV1Z74A6rEyr', 43668933685, 'http://i0.hdslb.com/bfs/archive/6b08897adf70c657eeb13c2bd39a2049ee776d1e.png', 'https://api.bilibili.com/x/player/v2?bvid=BV1Z74A6rEyr&cid=43668933685', '', 245, 'mv'),
    ('Chỉ Còn Một Đêm', 'Quang Hùng MasterD ft. F.HERO', '', 'https://www.bilibili.com/video/BV1tZ4w6xEas', 'BV1tZ4w6xEas', 43868294085, 'http://i0.hdslb.com/bfs/archive/62beaae35230fa3b573e45712eb4a7c0fa25ebb6.png', 'https://api.bilibili.com/x/player/v2?bvid=BV1tZ4w6xEas&cid=43868294085', '', 274, 'mv'),
    ('Ái Nữ', 'Yến Tatoo', '', 'https://www.bilibili.com/video/BV1Mbxs6DEAw', 'BV1Mbxs6DEAw', 43469507356, 'http://i0.hdslb.com/bfs/archive/abc27d834adb46f4753ffc305d3312530d974797.png', 'https://api.bilibili.com/x/player/v2?bvid=BV1Mbxs6DEAw&cid=43469507356', '', 174, 'mv'),
    ('Trí Khôn', 'Ngô Trúc Linh', '', 'https://www.bilibili.com/video/BV1mKxW62E54', 'BV1mKxW62E54', 43663360986, 'http://i0.hdslb.com/bfs/archive/8630ff3167d4d1cfae5e5c0daf618c7a9a8be442.png', 'https://api.bilibili.com/x/player/v2?bvid=BV1mKxW62E54&cid=43663360986', '', 181, 'mv'),
    ('Dễ Thương', 'Lê Huỳnh Bảo Ngọc × Bảo Thạch', '', 'https://www.bilibili.com/video/BV1Xdxp6WE73', 'BV1Xdxp6WE73', 43635183488, 'http://i0.hdslb.com/bfs/archive/ab3ac83ad5e15a404d75b91119a6546b4b8950af.png', 'https://api.bilibili.com/x/player/v2?bvid=BV1Xdxp6WE73&cid=43635183488', '', 179, 'mv'),
    ('Con Chuồn Chuồn', 'Hoàng Duyên × SƠN.K', '', 'https://www.bilibili.com/video/BV189xE6uEmD', 'BV189xE6uEmD', 43665001881, 'http://i2.hdslb.com/bfs/archive/f9e75f986ef3587aa61b000b9806080c4b18d801.png', 'https://api.bilibili.com/x/player/v2?bvid=BV189xE6uEmD&cid=43665001881', '', 189, 'mv'),
    ('Xuân Ơi Chào Xuân', 'LUNAS', '', 'https://www.bilibili.com/video/BV1HgxJ6tE1t', 'BV1HgxJ6tE1t', 43626269023, 'http://i2.hdslb.com/bfs/archive/d0ba24e9ce837f3a81b32546d75ace5b4f5ac426.png', 'https://api.bilibili.com/x/player/v2?bvid=BV1HgxJ6tE1t&cid=43626269023', '', 268, 'live'),
    ('Có Em Nè', 'Lê Huỳnh Bảo Ngọc × Nam Lê', '', 'https://www.bilibili.com/video/BV1ADxJ6cEAb', 'BV1ADxJ6cEAb', 43662706451, 'http://i1.hdslb.com/bfs/archive/a251fde8f976a66ff0530a520f5996fde62bc981.png', 'https://api.bilibili.com/x/player/v2?bvid=BV1ADxJ6cEAb&cid=43662706451', '', 182, 'mv'),
    ('Lá Ngọc Cành Vàng', 'Kiều Anh', '', 'https://www.bilibili.com/video/BV1Ggxn67ERc', 'BV1Ggxn67ERc', 43856560419, 'http://i1.hdslb.com/bfs/archive/0cdc9aadcfd461ab912b7a12eab0a19420eea256.png', 'https://api.bilibili.com/x/player/v2?bvid=BV1Ggxn67ERc&cid=43856560419', '', 258, 'mv'),
    ('Kén Cá Chọn Canh', 'Hòa Minzy × Tuấn Cry × Masew', '', 'https://www.bilibili.com/video/BV1FJxy6bE9B', 'BV1FJxy6bE9B', 43628563641, 'http://i0.hdslb.com/bfs/archive/d5659bc2f0e300c0001fbdc2b13b37c1745260ab.png', 'https://api.bilibili.com/x/player/v2?bvid=BV1FJxy6bE9B&cid=43628563641', '', 215, 'mv'),
    ('Em Ơi Lên Phố', 'Minh Vương M4U', '', 'https://www.bilibili.com/video/BV1gnx162EDi', 'BV1gnx162EDi', 43787354879, 'http://i1.hdslb.com/bfs/archive/ccd52d2094dde463363a4339a3ff4baa9fb231ee.png', 'https://api.bilibili.com/x/player/v2?bvid=BV1gnx162EDi&cid=43787354879', '', 287, 'mv'),
    ('Thủy Chung', 'Thương Võ ft. K-ICM', '', 'https://www.bilibili.com/video/BV1VQxC6mERx', 'BV1VQxC6mERx', 43637017672, 'http://i2.hdslb.com/bfs/archive/e97262ea2e6b0512407d5519d1858479f8f90a9c.png', 'https://api.bilibili.com/x/player/v2?bvid=BV1VQxC6mERx&cid=43637017672', '', 273, 'mv'),
    ('玛尼情歌', '上官红燕', '', 'https://www.bilibili.com/video/BV1XK4y1W7Ez', 'BV1XK4y1W7Ez', 286027173, 'http://i0.hdslb.com/bfs/archive/83774aca399de7bfdb84735d8c9e7f61f29c66db.jpg', 'https://api.bilibili.com/x/player/v2?bvid=BV1XK4y1W7Ez&cid=286027173', '', 206, 'mv') ON CONFLICT (bvid) DO UPDATE SET title = EXCLUDED.title, artist = EXCLUDED.artist, album = EXCLUDED.album, cover_url = EXCLUDED.cover_url, subtitle_url = EXCLUDED.subtitle_url, lyrics_text = EXCLUDED.lyrics_text, duration_seconds = EXCLUDED.duration_seconds, version = EXCLUDED.version;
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
        return json({ pagination: CONFIG.pagination, image: CONFIG.image, tracking: CONFIG.tracking, flavor_scale: CONFIG.flavor_scale, preferences: CONFIG.preferences, flavors: CONFIG.flavors, freshness: CONFIG.freshness });
      }
      if (path === "/api/version") {
        return json(await latestRelease(env));
      }
      if (typeof env.DATABASE_URL !== "string" || !env.DATABASE_URL) throw new Error("DATABASE_URL missing");
      const sql = neon(env.DATABASE_URL);
      if (path === "/api/music/tracks" && request.method === "GET") {
        await ensureSchema(sql);
        const rows = await sql`SELECT id, title, artist, album, bilibili_url, bvid, page, cid, cover_url, audio_url, video_url, lyrics_url, subtitle_url, lyrics_text, duration_seconds, play_count, version FROM music_tracks ORDER BY id ASC`;
        return json({ items: rows, total: rows.length });
      }
      if (path === "/api/music/plays" && request.method === "POST") {
        await ensureSchema(sql);
        const body = await request.json().catch(() => null);
        const bvid = typeof body?.bvid === "string" ? body.bvid : "";
        if (!/^BV[0-9A-Za-z]+$/.test(bvid)) return json({ error: "invalid bvid" }, 400);
        const rows = await sql`UPDATE music_tracks SET play_count = play_count + 1 WHERE bvid = ${bvid} RETURNING bvid, play_count`;
        if (!rows.length) return json({ error: "track not found" }, 404);
        return json(rows[0]);
      }
      // 全局搜索:B 站视频搜索代理。上游风控要求 wbi 签名 + buvid cookie(见
      // 顶部说明),缺一即 412。只回传 App 播放所需的字段并做净化:标题剥离
      // <em> 高亮、封面补 https、时长解析成秒。非 BV 行(直播/课堂等)过滤掉。
      if (path === "/api/music/search" && request.method === "GET") {
        const keyword = (url.searchParams.get("keyword") || "").trim().slice(0, 80);
        if (!keyword) return json({ error: "invalid keyword" }, 400);
        let data;
        try {
          const cookie = await buvidCookie();
          const mixin = await wbiMixin();
          const params = new URLSearchParams({ keyword, search_type: "video", page: "1", wts: String(Math.floor(Date.now() / 1000)) });
          const sorted = [...params.entries()].sort(([a], [b]) => (a < b ? -1 : 1)).map(([k, v]) => `${encodeURIComponent(k)}=${encodeURIComponent(v)}`).join("&");
          const wRid = createHash("md5").update(sorted + mixin).digest("hex");
          data = await bilibiliJson(`https://api.bilibili.com/x/web-interface/search/type?${sorted}&w_rid=${wRid}`, cookie);
        } catch (e) {
          return json({ error: "bilibili search failed" }, 502);
        }
        const items = (Array.isArray(data?.result) ? data.result : [])
          .filter(row => /^BV[0-9A-Za-z]+$/.test(row?.bvid || ""))
          .slice(0, 30)
          .map(row => ({ bvid: row.bvid, title: stripHighlight(row.title), author: row.author || "", duration_seconds: parseVideoDuration(row.duration), cover: httpsCover(row.pic), play: Number(row.play) || 0 }));
        return json({ items, total: items.length });
      }
      // 视频详情:为搜索结果解析播放所需的 cid(搜索结果本身不带 cid)。
      // pages 按序返回,App 端默认取第 1P。
      if (path === "/api/music/view" && request.method === "GET") {
        const bvid = url.searchParams.get("bvid") || "";
        if (!/^BV[0-9A-Za-z]+$/.test(bvid)) return json({ error: "invalid bvid" }, 400);
        let data;
        try {
          data = await bilibiliJson(`https://api.bilibili.com/x/web-interface/view?bvid=${bvid}`);
        } catch (e) {
          return json({ error: "bilibili view failed" }, 502);
        }
        return json({
          bvid: data.bvid,
          title: stripHighlight(data.title),
          author: data.owner?.name || "",
          cover: httpsCover(data.pic),
          duration_seconds: data.duration || null,
          cid: data.cid || null,
          pages: (Array.isArray(data.pages) ? data.pages : []).map(p => ({ page: p.page, cid: p.cid, title: stripHighlight(p.title || p.part || ""), duration_seconds: p.duration || null })),
        });
      }
      const streamMatch = path.match(/^\/api\/music\/tracks\/([^/]+)\/stream$/);
      if (streamMatch && request.method === "GET") {
        const bvid = decodeURIComponent(streamMatch[1]);
        // 可选 ?cid= 让曲库之外的视频也能解析流(搜索结果经 /api/music/view
        // 拿到 cid 后走同一条流式链路);库里存在该行时仍优先用库里的元数据。
        const queryCid = url.searchParams.get("cid");
        const overrideCid = queryCid && /^\d{1,15}$/.test(queryCid) ? Number(queryCid) : null;
        await ensureSchema(sql);
        const rows = await sql`SELECT bvid, cid, duration_seconds, subtitle_url FROM music_tracks WHERE bvid = ${bvid} LIMIT 1`;
        const rowCid = rows.length ? rows[0].cid : null;
        const cid = rowCid || overrideCid;
        if (!cid) return json({ error: "track stream metadata not found" }, 404);
        const query = new URLSearchParams({ fnval: "16", fnver: "0", fourk: "1", bvid, cid: String(cid) });
        const upstream = await fetch("https://api.bilibili.com/x/player/playurl?" + query.toString(), { headers: { "User-Agent": "youtube-music-ios/1.0", Referer: "https://www.bilibili.com/" } });
        if (!upstream.ok) return json({ error: "bilibili stream request failed" }, 502);
        const payload = await upstream.json();
        const dash = payload?.code === 0 ? payload.data?.dash : null;
        const audio = dash?.audio?.[0];
        const video = dash?.video?.[0];
        if (!audio && !video) return json({ error: "bilibili stream unavailable" }, 502);
        return json({ bvid, cid, duration_seconds: rows.length ? rows[0].duration_seconds : null, audio_url: audio?.baseUrl || audio?.base_url || "", video_url: video?.baseUrl || video?.base_url || "", subtitle_url: rows.length ? rows[0].subtitle_url || "" : "" });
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
          filters.push("(name ILIKE $1 OR brand_name ILIKE $1 OR origin_country ILIKE $1 OR manufacturer ILIKE $1 OR EXISTS (SELECT 1 FROM jsonb_array_elements(ingredients::jsonb) AS ing WHERE (CASE WHEN jsonb_typeof(ing) = 'string' THEN ing #>> '{}' ELSE ing->>'name' END) ILIKE $1))");
        }
        if (category) {
          params.push(category);
          filters.push(`categories::jsonb ?| ARRAY(SELECT name FROM categories WHERE parentcategories = $${params.length})`);
        }
        const lastModified = "(modify_at::jsonb->>(jsonb_array_length(modify_at::jsonb)-1))";
        if (today) filters.push(`${lastModified} = to_char(now(), 'YYYY-MM-DD')`);
        const base = filters.length ? `FROM foods WHERE ${filters.join(" AND ")}` : "FROM foods";
        const rows = await sql.query(`SELECT COUNT(*) OVER() AS total, id, name, brand_name, price, categories, ingredients, flavors, preference, worth_it, comment, freshness, modify_at, image_path, image_metadata, category_rank, origin_country, manufacturer ${base} ORDER BY ${lastModified} DESC, id DESC LIMIT ${limit} OFFSET ${offset}`, params);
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
        const rows = await sql.query(`SELECT id, name, brand_name, price, categories, ingredients, flavors, preference, worth_it, comment, freshness, modify_at, image_path, image_metadata, category_rank, origin_country, manufacturer FROM foods WHERE id = ${id}`, []);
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
        if (["name", "brand_name", "image_path", "origin_country", "manufacturer"].some(key => item[key] != null && typeof item[key] !== "string")) return json({ error: "invalid text field" }, 400);
        if (["categories", "ingredients", "flavors"].some(key => !Array.isArray(item[key])) || (item.comment != null && !Array.isArray(item.comment))) return json({ error: "invalid list field" }, 400);
        const price = normalizePrice(item.price);
        if (price === undefined) return json({ error: "invalid price" }, 400);
        const clientKey = typeof item.client_key === "string" ? item.client_key.trim() : "";
        if (clientKey.length > 64) return json({ error: "client_key too long" }, 400);
        await ensureSchema(sql);
        const rows = await sql`INSERT INTO foods (name, brand_name, price, categories, ingredients, flavors, preference, worth_it, freshness, modify_at, comment, image_path, image_metadata, client_key, origin_country, manufacturer) VALUES (${item.name || ""}, ${item.brand_name || ""}, ${price}, ${JSON.stringify(item.categories)}, ${JSON.stringify(item.ingredients)}, ${JSON.stringify(item.flavors)}, ${item.preference}, ${worthItValue(item.worth_it)}, ${item.freshness ?? ""}, jsonb_build_array(to_char(now(), 'YYYY-MM-DD'))::text, ${JSON.stringify(item.comment || [])}, ${item.image_path || ""}, ${JSON.stringify(item.image_metadata || {})}, ${clientKey}, ${item.origin_country || ""}, ${item.manufacturer || ""}) ON CONFLICT (client_key) WHERE client_key <> '' DO NOTHING RETURNING id`;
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
        if (["name", "brand_name", "image_path", "origin_country", "manufacturer"].some(key => f[key] !== undefined && typeof f[key] !== "string")) return json({ error: "invalid text field" }, 400);
        if (["categories", "ingredients", "flavors", "comment"].some(key => f[key] !== undefined && !Array.isArray(f[key]))) return json({ error: "invalid list field" }, 400);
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
