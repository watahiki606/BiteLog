/// <reference types="@cloudflare/vitest-pool-workers" />
import { env } from 'cloudflare:test';
import { describe, it, expect, beforeAll, beforeEach } from 'vitest';
import app from '../index';
import { issueSessionJwt } from '../middleware/auth';
import { applySchema } from '../test/schema';
import { countingDatabase } from '../test/countingDb';

beforeAll(() => applySchema(env.DB));

beforeEach(async () => {
  await env.DB.batch([
    env.DB.prepare('DELETE FROM user_food_stats'),
    env.DB.prepare('DELETE FROM log_items'),
    env.DB.prepare('DELETE FROM food_masters'),
  ]);
});

const HEADER = 'date,meal_type,brand_name,product_name,calories,carbs,fat,protein,portion_amount,portion_unit,dietary_fiber';

describe('POST /api/csv/import', () => {
  // 無料プランでは、1回の呼び出しで D1 に投げられるクエリが50回まで。超えると途中で止まり、一部だけ入る
  it('数年分の記録でも、D1 へのクエリ50回のうちに全部取り込む', async () => {
    const foods = 600;
    const lines = [HEADER];
    for (let i = 0; i < 6000; i++) {
      const day = String(1 + (i % 28)).padStart(2, '0');
      lines.push(`2026-01-${day},Lunch,店,食品${i % foods},100,10,5,5,1,皿,1`);
    }
    // 取り込む食品のうち1つは、ほかの人が先に作っている。記録はその食品につなぐ
    await env.DB.prepare(
      `INSERT INTO food_masters (id, brand_name, product_name, unique_key, created_by) VALUES ('shared', '店', '食品0', '店|食品0|皿', 'user-b')`
    ).run();
    const { db, usage } = countingDatabase(env.DB);
    const token = await issueSessionJwt('user-a', 'dev-and-test-secret');

    const res = await app.request('/api/csv/import', {
      method: 'POST',
      headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'text/csv' },
      body: lines.join('\n'),
    }, { ...env, DB: db });

    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({ created: 6000, skipped: 0, foodMastersCreated: foods - 1 });
    expect(usage.queries).toBeLessThanOrEqual(50);
    const stats = await env.DB.prepare(
      `SELECT COUNT(*) AS foods, MIN(usage_count) AS min, MAX(usage_count) AS max FROM user_food_stats WHERE user_id = 'user-a'`
    ).first();
    expect(stats).toEqual({ foods, min: 10, max: 10 });
    const shared = await env.DB.prepare(
      `SELECT COUNT(*) AS n FROM log_items WHERE user_id = 'user-a' AND food_master_id = 'shared'`
    ).first();
    expect(shared).toEqual({ n: 10 });
  });
});
