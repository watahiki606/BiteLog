/// <reference types="@cloudflare/vitest-pool-workers" />
import { SELF, env } from 'cloudflare:test';
import { describe, it, expect, beforeAll, beforeEach } from 'vitest';
import { issueSessionJwt } from '../middleware/auth';
import { applySchema } from '../test/schema';
import { countingDatabase } from '../test/countingDb';
import app from '../index';

const TEST_SECRET = 'dev-and-test-secret';

beforeAll(() => applySchema(env.DB));

beforeEach(async () => {
  await env.DB.batch([
    env.DB.prepare('DELETE FROM log_items'),
    env.DB.prepare('DELETE FROM food_masters'),
    env.DB.prepare('DELETE FROM body_measurements'),
  ]);
});

async function jwtFor(userId: string): Promise<string> {
  return issueSessionJwt(userId, TEST_SECRET);
}

async function authedFetch(userId: string, path: string) {
  return SELF.fetch(`http://localhost${path}`, {
    headers: { Authorization: `Bearer ${await jwtFor(userId)}` },
  });
}

function insertFoodMaster(id: string, vals: { calories?: number; protein?: number; portionSize?: number } = {}) {
  return env.DB.prepare(
    `INSERT INTO food_masters
       (id, product_name, unique_key, created_by, calories, protein, fat, net_carbs, dietary_fiber, portion_size)
     VALUES (?, ?, ?, 'tester', ?, ?, 0, 0, 0, ?)`
  ).bind(id, `Food ${id}`, `|Food ${id}|g`, vals.calories ?? 0, vals.protein ?? 0, vals.portionSize ?? 100);
}

function insertLog(id: string, userId: string, logDate: string, foodMasterId: string, servings: number) {
  return env.DB.prepare(
    `INSERT INTO log_items (id, user_id, timestamp, log_date, meal_type, number_of_servings, food_master_id)
     VALUES (?, ?, ?, ?, 'Breakfast', ?, ?)`
  ).bind(id, userId, `${logDate}T00:00:00Z`, logDate, servings, foodMasterId);
}

function insertBody(
  id: string, userId: string, measuredAt: string, weightKg: number, bodyFat?: number, sourceDate?: string,
) {
  return env.DB.prepare(
    `INSERT INTO body_measurements (id, user_id, measured_at, weight_kg, body_fat_percent, source_date)
     VALUES (?, ?, ?, ?, ?, ?)`
  ).bind(id, userId, measuredAt, weightKg, bodyFat ?? null, sourceDate ?? null);
}

type DailyRow = {
  date: string;
  calories: number; protein: number; fat: number; netCarbs: number; dietaryFiber: number;
  weightKg: number | null; bodyFatPercent: number | null;
};

async function getDaily(userId: string, from: string, to: string): Promise<DailyRow[]> {
  const res = await authedFetch(userId, `/api/statistics/daily?from=${from}&to=${to}`);
  expect(res.status).toBe(200);
  const { items } = await res.json<{ items: DailyRow[] }>();
  return items;
}

describe('認証', () => {
  it('未認証は 401', async () => {
    const res = await SELF.fetch('http://localhost/api/statistics/daily?from=2025-01-01&to=2025-01-31');
    expect(res.status).toBe(401);
  });
});

describe('GET /api/statistics/daily', () => {
  it('from/to が無ければ 400', async () => {
    const res = await authedFetch('user-a', '/api/statistics/daily');
    expect(res.status).toBe(400);
  });

  it('栄養と体組成が同じ日でマージされる', async () => {
    await env.DB.batch([
      insertFoodMaster('f1', { calories: 200, protein: 10, portionSize: 1 }),
      insertLog('l1', 'user-a', '2025-01-05', 'f1', 1),
      insertBody('b1', 'user-a', '2025-01-05T09:00:00.000Z', 50.0, 20.0),
    ]);
    const items = await getDaily('user-a', '2025-01-01', '2025-01-31');
    expect(items).toHaveLength(1);
    expect(items[0].date).toBe('2025-01-05');
    expect(items[0].calories).toBe(200);
    expect(items[0].protein).toBe(10);
    expect(items[0].weightKg).toBe(50.0);
    expect(items[0].bodyFatPercent).toBe(20.0);
  });

  it('栄養のみの日は体組成が null、体組成のみの日は栄養が 0', async () => {
    await env.DB.batch([
      insertFoodMaster('f1', { calories: 300, portionSize: 1 }),
      insertLog('l1', 'user-a', '2025-01-05', 'f1', 1),
      insertBody('b1', 'user-a', '2025-01-10T09:00:00.000Z', 51.0),
    ]);
    const items = await getDaily('user-a', '2025-01-01', '2025-01-31');
    expect(items.map((i) => i.date)).toEqual(['2025-01-05', '2025-01-10']);

    const nutriOnly = items[0];
    expect(nutriOnly.calories).toBe(300);
    expect(nutriOnly.weightKg).toBeNull();

    const bodyOnly = items[1];
    expect(bodyOnly.calories).toBe(0);
    expect(bodyOnly.weightKg).toBe(51.0);
  });

  it('同日に複数の体組成計測がある場合は平均される', async () => {
    await env.DB.batch([
      insertBody('b1', 'user-a', '2025-01-05T08:00:00.000Z', 50.0, 20.0),
      insertBody('b2', 'user-a', '2025-01-05T20:00:00.000Z', 52.0, 22.0),
    ]);
    const items = await getDaily('user-a', '2025-01-01', '2025-01-31');
    expect(items).toHaveLength(1);
    expect(items[0].weightKg).toBe(51.0);
    expect(items[0].bodyFatPercent).toBe(21.0);
  });

  it('除脂肪量も同日の平均で返る', async () => {
    await env.DB.batch([
      insertBody('b1', 'user-a', '2025-01-05T08:00:00.000Z', 50.0),
      insertBody('b2', 'user-a', '2025-01-05T20:00:00.000Z', 52.0),
      env.DB.prepare('UPDATE body_measurements SET lean_body_mass_kg = ? WHERE id = ?').bind(40.0, 'b1'),
      env.DB.prepare('UPDATE body_measurements SET lean_body_mass_kg = ? WHERE id = ?').bind(42.0, 'b2'),
    ]);
    const res = await authedFetch('user-a', '/api/statistics/daily?from=2025-01-01&to=2025-01-31');
    const { items } = await res.json<{ items: { leanBodyMassKg: number | null; muscleMassKg: number | null }[] }>();
    expect(items[0].leanBodyMassKg).toBe(41.0);
    expect(items[0].muscleMassKg).toBeNull();
  });

  it('期間外のデータは含まれず、他ユーザーのデータも混ざらない', async () => {
    await env.DB.batch([
      insertBody('b1', 'user-a', '2024-12-31T09:00:00.000Z', 49.0),
      insertBody('b2', 'user-a', '2025-01-05T09:00:00.000Z', 50.0),
      insertBody('b3', 'user-a', '2025-02-01T09:00:00.000Z', 53.0),
      insertBody('b4', 'user-b', '2025-01-05T09:00:00.000Z', 80.0),
    ]);
    const items = await getDaily('user-a', '2025-01-01', '2025-01-31');
    expect(items).toHaveLength(1);
    expect(items[0].date).toBe('2025-01-05');
    expect(items[0].weightKg).toBe(50.0);
  });

  it('結果は date 昇順で返る', async () => {
    await env.DB.batch([
      insertBody('b1', 'user-a', '2025-01-20T09:00:00.000Z', 50.0),
      insertBody('b2', 'user-a', '2025-01-05T09:00:00.000Z', 51.0),
      insertBody('b3', 'user-a', '2025-01-12T09:00:00.000Z', 52.0),
    ]);
    const items = await getDaily('user-a', '2025-01-01', '2025-01-31');
    expect(items.map((i) => i.date)).toEqual(['2025-01-05', '2025-01-12', '2025-01-20']);
  });

  it('朝の計測は measured_at の UTC 日付ではなく、測った地域の暦日 source_date に入る', async () => {
    // JST 2025-01-06 07:30 の計測。UTC では前日の 22:30。
    await env.DB.batch([
      insertFoodMaster('f1', { calories: 200, portionSize: 1 }),
      insertLog('l1', 'user-a', '2025-01-06', 'f1', 1),
      insertBody('b1', 'user-a', '2025-01-05T22:30:00.000Z', 53.1, 16.5, '2025-01-06'),
    ]);
    const items = await getDaily('user-a', '2025-01-01', '2025-01-31');
    expect(items).toHaveLength(1);
    expect(items[0].date).toBe('2025-01-06');
    expect(items[0].calories).toBe(200);
    expect(items[0].weightKg).toBe(53.1);
  });

  it('期間の絞り込みも source_date で行う', async () => {
    // source_date は期間の初日だが、measured_at の UTC 日付は期間の前日。
    await env.DB.batch([
      insertBody('b1', 'user-a', '2024-12-31T22:30:00.000Z', 53.1, 16.5, '2025-01-01'),
    ]);
    const items = await getDaily('user-a', '2025-01-01', '2025-01-31');
    expect(items.map((i) => i.date)).toEqual(['2025-01-01']);
  });
});

describe('GET /api/statistics/first-day', () => {
  async function getFirstDay(userId: string, db = env.DB): Promise<string | null> {
    const res = await app.request(
      '/api/statistics/first-day',
      { headers: { Authorization: `Bearer ${await jwtFor(userId)}` } },
      { ...env, DB: db },
    );
    expect(res.status).toBe(200);
    const { firstDay } = await res.json<{ firstDay: string | null }>();
    return firstDay;
  }

  it('記録も体組成も無ければ null', async () => {
    expect(await getFirstDay('user-a')).toBeNull();
  });

  it('記録と体組成のうち、いちばん古い暦日を返す。ほかの人のものは見ない', async () => {
    await env.DB.batch([
      insertFoodMaster('fm1'),
      insertLog('l1', 'user-a', '2025-03-01', 'fm1', 1),
      insertLog('l2', 'user-a', '2025-02-01', 'fm1', 1),
      insertLog('l3', 'user-b', '2024-01-01', 'fm1', 1),
      insertBody('b1', 'user-a', '2025-01-20T23:00:00.000Z', 50, undefined, '2025-01-21'),
    ]);
    expect(await getFirstDay('user-a')).toBe('2025-01-21');

    await insertBody('b2', 'user-a', '2025-01-10T09:00:00.000Z', 50).run();
    expect(await getFirstDay('user-a')).toBe('2025-01-10');
  });

  it('何年分あっても、全部は読まない', async () => {
    const statements = [insertFoodMaster('fm1')];
    for (let i = 0; i < 300; i++) {
      const day = new Date(Date.UTC(2024, 0, 1 + i)).toISOString().slice(0, 10);
      statements.push(insertLog(`l${i}`, 'user-a', day, 'fm1', 1));
      statements.push(insertBody(`b${i}`, 'user-a', `${day}T09:00:00.000Z`, 50));
    }
    await env.DB.batch(statements);
    const { db, usage } = countingDatabase(env.DB);

    expect(await getFirstDay('user-a', db)).toBe('2024-01-01');
    expect(usage.rowsRead).toBeLessThan(10);
  });
});
