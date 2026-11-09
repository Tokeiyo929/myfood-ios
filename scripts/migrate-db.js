// DATABASE_URL must target the database being upgraded.
const { neon } = require('@neondatabase/serverless');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');

async function main() {
  if (!process.env.DATABASE_URL) throw new Error('DATABASE_URL required');
  const sql = neon(process.env.DATABASE_URL);
  await sql.query(readFileSync(join(__dirname, '../migrations/legacy.sql'), 'utf8'));
  console.log('Legacy database migration complete');
}

main().catch(error => { console.error(error.message); process.exitCode = 1; });
