-- Upgrade databases created before dbdcab7; run explicitly, never on requests.
DO $schema$ BEGIN
  CREATE TABLE IF NOT EXISTS foods (id SERIAL PRIMARY KEY, name VARCHAR(255) NOT NULL, brand_name VARCHAR(255) NOT NULL DEFAULT '', price JSONB, categories TEXT NOT NULL DEFAULT '[]', ingredients TEXT NOT NULL, flavors TEXT NOT NULL, preference VARCHAR(32) NOT NULL, modify_at TEXT NOT NULL DEFAULT '[]', image_path VARCHAR(500) NOT NULL DEFAULT '', image_metadata TEXT NOT NULL DEFAULT '{}', client_key VARCHAR(64) NOT NULL DEFAULT '');
  ALTER TABLE foods ADD COLUMN IF NOT EXISTS client_key VARCHAR(64) NOT NULL DEFAULT '';
  ALTER TABLE foods ADD COLUMN IF NOT EXISTS comment TEXT NOT NULL DEFAULT '[]';
  ALTER TABLE foods ADD COLUMN IF NOT EXISTS worth_it VARCHAR(4) NOT NULL DEFAULT '';
  ALTER TABLE foods ADD COLUMN IF NOT EXISTS freshness VARCHAR(8) NOT NULL DEFAULT '';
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
END $schema$;
