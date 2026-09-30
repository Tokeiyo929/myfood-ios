// MyFood Cloudflare Worker - API gateway
import { neon } from "@neondatabase/serverless";

const CONFIG = {
  pagination: { page_size: 5, ingredient_page_size: 200, max_page_size: 50, scroll_threshold: 160 },
  image: { max_dimension: 320, quality: 0.35, signed_url_expiry: 900 },
  flavor_scale: { default_level: 50, min_level: 0, max_level: 100, low_threshold: 25, mid_threshold: 50, high_threshold: 75 },
  preferences: {
    excellent: { value: "推荐吃", label: "推荐吃", level: 100, face: "😄" },
    good: { value: "偏好吃", label: "偏好吃", level: 50, face: "🙂" },
    bad: { value: "偏难吃", label: "偏难吃", level: 0, face: "😞" },
  },
  flavors: ["酸", "甜", "苦", "辣", "咸"],
};

const json = (v, status = 200) => new Response(JSON.stringify(v), {
  status, headers: { "Content-Type": "application/json; charset=utf-8", "Cache-Control": "no-store" },
});

async function cosSignedUrl(env, key) {
  if (!key) return "";
  const { COS_SECRET_ID: secretId, COS_SECRET_KEY: secretKey, COS_BUCKET: bucket, COS_REGION: region } = env;
  const host = `${bucket}.cos.${region}.myqcloud.com`;
  const path = "/" + key;
  const formatStr = `get
${path}

host=${host}
`;
  const sha1Hex = await sha1HexStr(formatStr);
  const now = Math.floor(Date.now() / 1000) - 60;
  const end = now + 900;
  const signTime = `${now};${end}`;
  const strToSign = `sha1
${signTime}
${sha1Hex}
`;
  const signKey = await sha1Hmac(signTime, secretKey);
  const signature = await hmacSha1(strToSign, signKey);
  const q = `q-sign-algorithm=sha1&q-ak=${secretId}&q-sign-time=${signTime}&q-key-time=${signTime}&q-header-list=host&q-url-param-list=&q-signature=${signature}`;
  return `https://${host}/${key}?${q}`;
}

async function sha1HexStr(data) {
  const buf = await crypto.subtle.digest("SHA-1", new TextEncoder().encode(data));
  return hex(new Uint8Array(buf));
}

async function sha1Hmac(data, key) {
  const enc = new TextEncoder();
  const cryptoKey = await crypto.subtle.importKey("raw", enc.encode(key), { name: "HMAC", hash: "SHA-1" }, false, ["sign"]);
  const sig = await crypto.subtle.sign("HMAC", cryptoKey, enc.encode(data));
  return hex(new Uint8Array(sig));
}
async function hmacSha1(data, key) {
  const enc = new TextEncoder();
  const cryptoKey = await crypto.subtle.importKey("raw", enc.encode(key), { name: "HMAC", hash: "SHA-1" }, false, ["sign"]);
  const sig = await crypto.subtle.sign("HMAC", cryptoKey, enc.encode(data));
  return hex(new Uint8Array(sig));
}
function hex(buf) { return [...buf].map(b => b.toString(16).padStart(2, "0")).join(""); }

async function cosPut(env, key, body, contentType) {
  const { COS_SECRET_ID: secretId, COS_SECRET_KEY: secretKey, COS_BUCKET: bucket, COS_REGION: region } = env;
  const host = `${bucket}.cos.${region}.myqcloud.com`;
  const now = Math.floor(Date.now() / 1000);
  const signTime = `${now - 60};${now + 3600}`;
  const keyStr = `host=${host}`;
  const signKey = await sha1Hmac(signTime, secretKey);
  const stringToSign = `put\n/${key}\n${keyStr}\n`;
  const signature = await hmacSha1(stringToSign, signKey);
  const auth = `q-sign-algorithm=sha1&q-ak=${secretId}&q-sign-time=${signTime}&q-key-time=${signTime}&q-header-list=host&q-url-param-list=&q-signature=${signature}`;
  const url = `https://${host}/${key}`;
  await fetch(url, { method: "PUT", headers: { Host: host, Authorization: auth, "Content-Type": contentType }, body });
}

async function ensureSchema(sql) {
  await sql`CREATE TABLE IF NOT EXISTS foods (id SERIAL PRIMARY KEY, name VARCHAR(255) NOT NULL, brand_name VARCHAR(255) NOT NULL DEFAULT '', price NUMERIC(10, 2), categories TEXT NOT NULL DEFAULT '[]', ingredients TEXT NOT NULL, flavors TEXT NOT NULL, preference VARCHAR(32) NOT NULL, reason VARCHAR(500) NOT NULL DEFAULT '', repurchase_count INTEGER NOT NULL DEFAULT 0, image_path VARCHAR(500) NOT NULL DEFAULT '', image_metadata TEXT NOT NULL DEFAULT '{}', client_key VARCHAR(64) NOT NULL DEFAULT '')`;
  await sql`CREATE TABLE IF NOT EXISTS categories (id SERIAL PRIMARY KEY, name VARCHAR(255) UNIQUE NOT NULL, parentcategories VARCHAR(255) NOT NULL DEFAULT '')`;
  await sql`CREATE TABLE IF NOT EXISTS ingredients (id SERIAL PRIMARY KEY, name VARCHAR(255) UNIQUE NOT NULL)`;
}

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    const path = url.pathname;

    if (path === "/api/config") {
      return json({ pagination: CONFIG.pagination, image: CONFIG.image, flavor_scale: CONFIG.flavor_scale, preferences: CONFIG.preferences, flavors: CONFIG.flavors });
    }

    const sql = neon(env.DATABASE_URL);

    try {
      if (path === "/api/foods" && request.method === "GET") {
        const page = Math.max(Number(url.searchParams.get("page")) || 1, 1);
        const search = (url.searchParams.get("search") || "").trim();
        const category = (url.searchParams.get("category") || "").trim();
        const limit = Math.min(Math.max(Number(url.searchParams.get("limit")) || CONFIG.pagination.page_size, 1), CONFIG.pagination.max_page_size);
        const offset = (page - 1) * limit;
        await ensureSchema(sql);
        const searchLike = `%${search}%`;
        const catFilter = category ? ` AND categories::jsonb ?| ARRAY(SELECT name FROM categories WHERE parentcategories = $4)` : "";
        const params = [searchLike, searchLike, searchLike];
        if (category) params.push(category);
        const base = `FROM foods WHERE (name ILIKE $1 OR brand_name ILIKE $2 OR EXISTS (SELECT 1 FROM jsonb_array_elements(ingredients::jsonb) AS ing WHERE (CASE WHEN jsonb_typeof(ing) = 'string' THEN ing #>> '{}' ELSE ing->>'name' END) ILIKE $3))${catFilter}`;
        const totalRes = await sql.query(`SELECT COUNT(*) AS total ${base}`, params);
        const total = Number(totalRes[0].total);
        const rows = await sql.query(`SELECT id, name, brand_name, price, categories, ingredients, flavors, preference, reason, repurchase_count, image_path, image_metadata ${base} ORDER BY id DESC LIMIT ${limit} OFFSET ${offset}`, params);
        const items = await Promise.all(rows.map(async r => ({
          ...r,
          price: r.price === null ? null : Number(r.price),
          ingredients: JSON.parse(r.ingredients),
          flavors: JSON.parse(r.flavors),
          categories: JSON.parse(r.categories),
          image_path: r.image_path ? await cosSignedUrl(env, r.image_path) : "",
          image_metadata: JSON.parse(r.image_metadata),
        })));
        return json({ items, total });
      }
      if (path === "/api/categories" && request.method === "GET") {
        await ensureSchema(sql);
        const rows = await sql`SELECT id, name, parentcategories FROM categories ORDER BY id`;
        return json({ items: rows });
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
        if (!file) return json({ error: "no image" }, 400);
        const buf = await file.arrayBuffer();
        const extMatch = (file.name || "").match(/\.([a-z0-9]+)$/i);
        const ext = extMatch ? "." + extMatch[1].toLowerCase() : ".jpg";
        const key = "myfood/" + crypto.randomUUID() + ext;
        await cosPut(env, key, buf, file.type || "image/jpeg");
        return json({ path: key, metadata: {} });
      }
      if (path === "/api/ingredients" && request.method === "POST") {
        const body = await request.json();
        const name = (body.name || "").trim();
        await ensureSchema(sql);
        const rows = await sql`INSERT INTO ingredients (name) VALUES (${name}) ON CONFLICT (name) DO UPDATE SET name = EXCLUDED.name RETURNING id, name`;
        return json(rows[0], 201);
      }
      if (path === "/api/foods" && request.method === "POST") {
        const item = await request.json();
        const clientKey = item.client_key || "";
        await ensureSchema(sql);
        let rows;
        try {
          rows = await sql`INSERT INTO foods (name, brand_name, price, categories, ingredients, flavors, preference, reason, image_path, image_metadata, client_key) VALUES (${item.name || ""}, ${item.brand_name || ""}, ${item.price}, ${JSON.stringify(item.categories || [])}, ${JSON.stringify(item.ingredients || [])}, ${JSON.stringify(item.flavors || [])}, ${item.preference || ""}, ${item.reason || ""}, ${item.image_path || ""}, ${JSON.stringify(item.image_metadata || {})}, ${clientKey}) ON CONFLICT (client_key) WHERE client_key <> '' DO NOTHING RETURNING id`;
        } catch (e) {
          rows = await sql`SELECT id FROM foods WHERE client_key = ${clientKey}`;
        }
        const newId = rows[0] ? rows[0].id : null;
        return json({ id: newId });
      }
      if (path.startsWith("/api/foods/") && request.method === "PATCH") {
        const id = Number(path.split("/").pop());
        const item = await request.json();
        await ensureSchema(sql);
        // 支持更新完整字段（产品名/品牌/价格/类别/原料/味道/偏好/理由）
        if (item.fields) {
          // 详情面板保存：更新完整字段
          const f = item.fields;
          await sql`UPDATE foods SET name = ${f.name || ""}, brand_name = ${f.brand_name || ""}, price = ${f.price}, categories = ${JSON.stringify(f.categories || [])}, ingredients = ${JSON.stringify(f.ingredients || [])}, flavors = ${JSON.stringify(f.flavors || [])}, preference = ${f.preference || ""}, reason = ${f.reason || ""} WHERE id = ${id}`;
        } else {
          // 简版更新：只改偏好/理由（保留原有复购计数逻辑）
          await sql`UPDATE foods SET preference = ${item.preference}, reason = ${item.reason}, repurchase_count = repurchase_count + ${item.preference === CONFIG.preferences.good.value ? 1 : 0} WHERE id = ${id}`;
        }
        return json({ id });
      }
      return json({ error: "not found" }, 404);
    } catch (e) {
      return json({ error: e ? (e.message || String(e)) : "unknown", stack: (e && e.stack) ? e.stack.split("\n").slice(0, 3).join(" | ") : "" }, 500);
    }
  },
};
