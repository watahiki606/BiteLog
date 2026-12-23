/// <reference types="@cloudflare/vitest-pool-workers" />
import { env } from 'cloudflare:test';
import { describe, it, expect, beforeAll } from 'vitest';
import { applySchema, applySql } from '../test/schema';
import idNocase from '../../migrations/0012_log_items_id_nocase.sql?raw';

// 本番の log_items を作り直す 0012 が、行と外部キーとインデックスを変えずに、大文字の id で引けるようにするか

// 0012 を当てる前の本番の sqlite_master の文
const PRODUCTION_LOG_ITEMS = `
CREATE TABLE "log_items" (id TEXT PRIMARY KEY, user_id TEXT NOT NULL, timestamp TEXT NOT NULL, log_date TEXT NOT NULL,
  meal_type TEXT NOT NULL CHECK(meal_type IN ('Breakfast','Lunch','Dinner','Snack')), number_of_servings REAL NOT NULL DEFAULT 1.0,
  food_master_id TEXT COLLATE NOCASE REFERENCES food_masters(id) ON DELETE SET NULL, nutrition_snapshot_json TEXT,
  is_master_deleted INTEGER NOT NULL DEFAULT 0);
CREATE INDEX idx_log_items_user_date ON log_items(user_id, log_date);
CREATE INDEX idx_log_items_timestamp ON log_items(timestamp);
`;

const LOWER_ID = '8d1e4b2a-5c3f-4a6e-b7d9-0e1f2a3b4c5d';

async function snapshot() {
  const rows = await env.DB.prepare('SELECT * FROM log_items ORDER BY id').all();
  const foreignKeys = await env.DB.prepare("SELECT * FROM pragma_foreign_key_list('log_items')").all();
  const indexes = await env.DB.prepare(
    `SELECT il.name, il.origin, ii.seqno, ii.name AS column
     FROM pragma_index_list('log_items') il, pragma_index_info(il.name) ii
     ORDER BY il.name, ii.seqno`,
  ).all();
  return { rows: rows.results, foreignKeys: foreignKeys.results, indexes: indexes.results };
}

describe('0012 log_items.id を大文字小文字を区別せずに比べる', () => {
  let before: Awaited<ReturnType<typeof snapshot>>;

  beforeAll(async () => {
    await applySchema(env.DB);
    await env.DB.prepare('DROP TABLE log_items').run();
    await applySql(env.DB, PRODUCTION_LOG_ITEMS);

    await env.DB.prepare(
      `INSERT INTO food_masters (id, product_name, unique_key, created_by, calories, portion_size)
       VALUES ('FM-MIG', 'Food mig', '|Food mig|g', 'tester', 200, 100)`,
    ).run();
    await env.DB.batch([
      env.DB.prepare(
        `INSERT INTO log_items (id, user_id, timestamp, log_date, meal_type, number_of_servings, food_master_id)
         VALUES (?, 'user-a', '2026-12-23T10:00:00Z', '2026-12-23', 'Dinner', 150, 'FM-MIG')`,
      ).bind(LOWER_ID),
      env.DB.prepare(
        `INSERT INTO log_items
           (id, user_id, timestamp, log_date, meal_type, number_of_servings, nutrition_snapshot_json, is_master_deleted)
         VALUES ('A1B2C3D4-0000-4000-8000-000000000001', 'user-b', '2026-12-22T23:00:00Z', '2026-12-23', 'Snack', 1,
                 '{"calories":80}', 1)`,
      ),
    ]);

    before = await snapshot();
    await applySql(env.DB, idNocase);
  });

  it('行の値と件数は変わらない', async () => {
    expect(before.rows).toHaveLength(2);
    expect((await snapshot()).rows).toEqual(before.rows);
  });

  it('外部キーは変わらない', async () => {
    expect(before.foreignKeys).toMatchObject([{ table: 'food_masters', from: 'food_master_id', to: 'id', on_delete: 'SET NULL' }]);
    expect((await snapshot()).foreignKeys).toEqual(before.foreignKeys);
  });

  it('インデックスの名前と列は変わらない', async () => {
    expect(before.indexes).toMatchObject([
      { name: 'idx_log_items_timestamp', column: 'timestamp' },
      { name: 'idx_log_items_user_date', column: 'user_id' },
      { name: 'idx_log_items_user_date', column: 'log_date' },
      { name: 'sqlite_autoindex_log_items_1', column: 'id' },
    ]);
    expect((await snapshot()).indexes).toEqual(before.indexes);
  });

  it('小文字で入れた記録を大文字の id で引ける', async () => {
    const row = await env.DB.prepare('SELECT id FROM log_items WHERE id = ?').bind(LOWER_ID.toUpperCase()).first();
    expect(row).toEqual({ id: LOWER_ID });
  });
});
