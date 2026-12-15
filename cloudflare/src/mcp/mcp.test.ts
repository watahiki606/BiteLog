/// <reference types="@cloudflare/vitest-pool-workers" />
import { env } from 'cloudflare:test';
import { describe, it, expect, beforeAll, beforeEach } from 'vitest';
import { applySchema } from '../test/schema';
import { call, connect } from '../test/oauthClient';

const READER = 'google:reader';
const WRITER = 'google:writer';
const OTHER = 'google:other';

// ツールは UUID の形の id だけを受け付ける
const F1 = '00000000-0000-4000-8000-0000000000f1';
const F2 = '00000000-0000-4000-8000-0000000000f2';
const MISSING = '00000000-0000-4000-8000-00000000dead';
const A_ITEM = '00000000-0000-4000-8000-0000000000a1';
const L1 = '00000000-0000-4000-8000-0000000000b1';
const L2 = '00000000-0000-4000-8000-0000000000b2';
const MINE = '00000000-0000-4000-8000-0000000000c1';

let readToken: string;
let writeToken: string;
let otherToken: string;

beforeAll(async () => {
  await applySchema(env.DB);
  [readToken, writeToken, otherToken] = await Promise.all([
    connect(READER, 'read'),
    connect(WRITER, 'write'),
    connect(OTHER, 'write'),
  ]);
});

beforeEach(async () => {
  await env.DB.batch([
    env.DB.prepare('DELETE FROM log_items'),
    env.DB.prepare('DELETE FROM user_food_stats'),
    env.DB.prepare('DELETE FROM body_measurements'),
    env.DB.prepare('DELETE FROM food_masters'),
  ]);
});

type Rpc = { status: number; body: any };

async function rpc(token: string | null, method: string, params?: unknown, headers: Record<string, string> = {}): Promise<Rpc> {
  const res = await call('/mcp', {
    method: 'POST',
    headers: {
      'Content-Type': 'application/json',
      ...(token ? { Authorization: `Bearer ${token}` } : {}),
      ...headers,
    },
    body: JSON.stringify({ jsonrpc: '2.0', id: 1, method, params }),
  });
  const text = await res.text();
  return { status: res.status, body: text ? JSON.parse(text) : null };
}

async function tool(token: string, name: string, args: unknown) {
  const { body } = await rpc(token, 'tools/call', { name, arguments: args });
  return body.result;
}

function addFood(id: string, name: string, vals: { calories?: number; protein?: number; portionSize?: number; unit?: string } = {}) {
  return env.DB.prepare(
    `INSERT INTO food_masters
       (id, brand_name, product_name, unique_key, created_by, calories, protein, portion_size, portion_unit)
     VALUES (?, 'Brand', ?, ?, 'someone', ?, ?, ?, ?)`,
  ).bind(id, name, `Brand|${name}|${vals.unit ?? 'g'}`, vals.calories ?? 0, vals.protein ?? 0, vals.portionSize ?? 100, vals.unit ?? 'g').run();
}

function addLog(id: string, userId: string, date: string, mealType: string, foodId: string, servings: number) {
  return env.DB.prepare(
    `INSERT INTO log_items (id, user_id, timestamp, log_date, meal_type, number_of_servings, food_master_id)
     VALUES (?, ?, ?, ?, ?, ?, ?)`,
  ).bind(id, userId, `${date}T00:00:00Z`, date, mealType, servings, foodId).run();
}

describe('initialize と一覧', () => {
  it('initialize は対応する版を返し、対応外の版には最新を返す', async () => {
    const ok = await rpc(readToken, 'initialize', { protocolVersion: '2025-06-18', capabilities: {}, clientInfo: { name: 't', version: '1' } });
    expect(ok.body.result.protocolVersion).toBe('2025-06-18');
    expect(ok.body.result.capabilities).toEqual({ tools: {} });
    expect(ok.body.result.serverInfo).toMatchObject({ name: 'bitelog', title: 'BiteLog' });
    expect(ok.body.result.instructions).toEqual(expect.any(String));

    const future = await rpc(readToken, 'initialize', { protocolVersion: '2099-01-01' });
    expect(future.body.result.protocolVersion).toBe('2025-11-25');
  });

  it('tools/list は、見るだけのトークンには書き込みの2本を出さない', async () => {
    const names = async (token: string) => (await rpc(token, 'tools/list')).body.result.tools.map((t: { name: string }) => t.name);
    expect(await names(readToken)).toEqual(['get_day', 'search_foods', 'get_stats', 'get_body_measurements']);
    expect(await names(writeToken)).toEqual([
      'get_day', 'search_foods', 'log_food', 'delete_log_item', 'get_stats', 'get_body_measurements',
    ]);
  });

  it('各ツールに説明、入力のスキーマ、注釈がある', async () => {
    const { tools } = (await rpc(writeToken, 'tools/list')).body.result;
    for (const t of tools) {
      expect(t.description.length).toBeGreaterThan(20);
      expect(t.inputSchema.type).toBe('object');
      expect(t.annotations.openWorldHint).toBe(false);
    }
    const byName = Object.fromEntries(tools.map((t: { name: string; annotations: object }) => [t.name, t.annotations]));
    expect(byName.get_day).toMatchObject({ readOnlyHint: true, destructiveHint: false });
    expect(byName.log_food).toMatchObject({ readOnlyHint: false, destructiveHint: false });
    expect(byName.delete_log_item).toMatchObject({ readOnlyHint: false, destructiveHint: true });
  });
});

describe('HTTP の入口', () => {
  it('Origin 付きは 403、GET は 405、対応外の版のヘッダーは 400', async () => {
    expect((await rpc(readToken, 'ping', undefined, { Origin: 'https://evil.example' })).status).toBe(403);
    expect((await rpc(readToken, 'ping', undefined, { 'MCP-Protocol-Version': '2026-07-28' })).status).toBe(400);
    expect((await rpc(readToken, 'ping', undefined, { 'MCP-Protocol-Version': '2025-06-18' })).status).toBe(200);
    const get = await call('/mcp', { method: 'GET', headers: { Authorization: `Bearer ${readToken}` } });
    expect(get.status).toBe(405);
    expect(get.headers.get('Allow')).toBe('POST');
    const del = await call('/mcp', { method: 'DELETE', headers: { Authorization: `Bearer ${readToken}` } });
    expect(del.status).toBe(405);
  });

  it('通知は 202 で本文なし、batch は -32600、未知のメソッドは -32601', async () => {
    const post = (body: unknown) =>
      call('/mcp', {
        method: 'POST',
        headers: { Authorization: `Bearer ${readToken}`, 'Content-Type': 'application/json' },
        body: JSON.stringify(body),
      });
    const notification = await post({ jsonrpc: '2.0', method: 'notifications/initialized' });
    expect(notification.status).toBe(202);
    expect(await notification.text()).toBe('');

    const batch = await post([{ jsonrpc: '2.0', id: 1, method: 'ping' }]);
    expect(((await batch.json()) as any).error.code).toBe(-32600);

    expect((await rpc(readToken, 'resources/list')).body.error.code).toBe(-32601);
  });

  it('見るだけのトークンで log_food を呼ぶと、スコープ不足の 403 で断られ、何も記録されない', async () => {
    await addFood(F1, 'Rice');
    const res = await call('/mcp', {
      method: 'POST',
      headers: { Authorization: `Bearer ${readToken}`, 'Content-Type': 'application/json' },
      body: JSON.stringify({
        jsonrpc: '2.0', id: 1, method: 'tools/call',
        params: { name: 'log_food', arguments: { foodId: F1, date: '2025-01-01', mealType: 'Lunch' } },
      }),
    });
    expect(res.status).toBe(403);
    expect(res.headers.get('WWW-Authenticate')).toContain('insufficient_scope');
    expect(res.headers.get('WWW-Authenticate')).toContain('bitelog:write');
    const count = await env.DB.prepare('SELECT COUNT(*) AS n FROM log_items').first<number>('n');
    expect(count).toBe(0);
  });
});

describe('search_foods', () => {
  it('名前で探し、基準量あたりの栄養素と前回の量を返し、内部向けの値を落とす', async () => {
    await addFood(F1, 'Chicken breast', { calories: 120, protein: 23, portionSize: 100 });
    await addFood(F2, 'Rice', { calories: 160 });
    await env.DB.prepare(
      `INSERT INTO user_food_stats (user_id, food_master_id, usage_count, last_used_date, last_number_of_servings)
       VALUES (?, ?, 2, datetime('now'), 150)`,
    ).bind(READER, F1).run();

    const result = await tool(readToken, 'search_foods', { query: 'chicken' });
    expect(result.isError).toBeUndefined();
    const { foods } = result.structuredContent;
    expect(foods).toHaveLength(1);
    expect(foods[0]).toMatchObject({
      id: F1, brandName: 'Brand', productName: 'Chicken breast', portionSize: 100, portionUnit: 'g', lastAmount: 150,
    });
    expect(foods[0].nutrientsPerPortion).toMatchObject({ calories: 120, protein: 23 });
    expect(Object.keys(foods[0])).not.toContain('createdBy');
    expect(Object.keys(foods[0])).not.toContain('uniqueKey');
    expect(JSON.parse(result.content[0].text)).toEqual(result.structuredContent);
  });

  it('0件なら候補なしの文を返し、何も作らない', async () => {
    const result = await tool(writeToken, 'search_foods', { query: 'nonexistent food' });
    expect(result.structuredContent.foods).toEqual([]);
    expect(result.structuredContent.message).toContain('register the food in the BiteLog app');
    const count = await env.DB.prepare('SELECT COUNT(*) AS n FROM food_masters').first<number>('n');
    expect(count).toBe(0);
  });

  it('limit の範囲外と空の検索語は、直せる言葉のエラーで返す', async () => {
    const tooMany = await tool(readToken, 'search_foods', { query: 'rice', limit: 100 });
    expect(tooMany.isError).toBe(true);
    expect(tooMany.content[0].text).toContain('"limit"');
    const empty = await tool(readToken, 'search_foods', { query: '  ' });
    expect(empty.isError).toBe(true);
    expect(empty.content[0].text).toContain('"query"');
  });
});

describe('log_food と get_day', () => {
  it('食品を記録すると、栄養は量を基準量で按分し、get_day に合計と目標との残りが出る', async () => {
    await addFood(F1, 'Chicken breast', { calories: 120, protein: 20, portionSize: 100 });

    const logged = await tool(writeToken, 'log_food', { foodId: F1, date: '2025-03-10', mealType: 'Lunch', amount: 150 });
    expect(logged.isError).toBeUndefined();
    expect(logged.structuredContent.logged).toMatchObject({
      date: '2025-03-10', mealType: 'Lunch', productName: 'Chicken breast', amount: 150, unit: 'g',
      nutrients: { calories: 180, protein: 30 },
    });

    const day = (await tool(writeToken, 'get_day', { date: '2025-03-10' })).structuredContent;
    expect(day.items).toEqual([
      { id: logged.structuredContent.logged.id, mealType: 'Lunch', brandName: 'Brand', productName: 'Chicken breast', amount: 150, unit: 'g' },
    ]);
    expect(day.meals.Lunch).toMatchObject({ calories: 180, protein: 30 });
    expect(day.total).toMatchObject({ calories: 180, protein: 30 });
    expect(day.goal).toEqual({ protein: 150, fat: 80, netCarbs: 250, dietaryFiber: 25 });
    expect(day.remaining).toMatchObject({ protein: 120, fat: 80 });
    expect(day.remaining).not.toHaveProperty('calories');
  });

  it('量を省くと、使ったことのある食品は前回の量、無い食品は基準量で記録する', async () => {
    await addFood(F1, 'Rice', { portionSize: 150 });
    const first = await tool(writeToken, 'log_food', { foodId: F1, date: '2025-03-10', mealType: 'Dinner' });
    expect(first.structuredContent.logged.amount).toBe(150);
    await env.DB.prepare(`UPDATE user_food_stats SET last_number_of_servings = 90 WHERE user_id = ?`).bind(WRITER).run();
    const second = await tool(writeToken, 'log_food', { foodId: F1, date: '2025-03-11', mealType: 'Dinner' });
    expect(second.structuredContent.logged.amount).toBe(90);
  });

  it('存在しない食品は記録せず、日付や食事や量の誤りも記録しない', async () => {
    await addFood(F1, 'Rice');
    const bad = [
      { foodId: MISSING, date: '2025-03-10', mealType: 'Lunch' },
      { foodId: F1, date: '2025-02-30', mealType: 'Lunch' },
      { foodId: F1, date: '2025-03-10', mealType: 'Brunch' },
      { foodId: F1, date: '2025-03-10', mealType: 'Lunch', amount: -5 },
      { foodId: F1, date: '2025-03-10', mealType: 'Lunch', amount: 0 },
      { foodId: F1, date: '2025-03-10', mealType: 'Lunch', amount: 'lots' },
    ];
    for (const args of bad) {
      const result = await tool(writeToken, 'log_food', args);
      expect(result.isError, JSON.stringify(args)).toBe(true);
    }
    const count = await env.DB.prepare('SELECT COUNT(*) AS n FROM log_items').first<number>('n');
    expect(count).toBe(0);
  });

  it('記録の無い日は空の一覧と、目標どおりの残りを返す', async () => {
    const day = (await tool(readToken, 'get_day', { date: '2025-03-12' })).structuredContent;
    expect(day.items).toEqual([]);
    expect(day.total.calories).toBe(0);
    expect(day.remaining.protein).toBe(150);
  });
});

describe('利用者の分離', () => {
  it('利用者 A の記録は B の get_day に出ず、B の delete_log_item は「無い」になり、A の記録は残る', async () => {
    await addFood(F1, 'Rice');
    await addLog(A_ITEM, WRITER, '2025-03-10', 'Lunch', F1, 100);

    const day = (await tool(otherToken, 'get_day', { date: '2025-03-10' })).structuredContent;
    expect(day.items).toEqual([]);
    expect(day.total.calories).toBe(0);

    const deleted = await tool(otherToken, 'delete_log_item', { id: A_ITEM });
    expect(deleted.isError).toBe(true);
    expect(deleted.content[0].text).toContain('No log item');
    const stillThere = await env.DB.prepare('SELECT COUNT(*) AS n FROM log_items WHERE id = ?').bind(A_ITEM).first<number>('n');
    expect(stillThere).toBe(1);

    const own = (await tool(writeToken, 'get_day', { date: '2025-03-10' })).structuredContent;
    expect(own.items).toHaveLength(1);
  });

  it('自分の記録は delete_log_item で消せる', async () => {
    await addFood(F1, 'Rice');
    await addLog(MINE, WRITER, '2025-03-10', 'Lunch', F1, 100);
    const result = await tool(writeToken, 'delete_log_item', { id: MINE });
    expect(result.structuredContent).toEqual({ deleted: MINE });
    const count = await env.DB.prepare('SELECT COUNT(*) AS n FROM log_items').first<number>('n');
    expect(count).toBe(0);
  });

  it('id に一括削除の道の名前を渡しても、記録は消えない', async () => {
    await addFood(F1, 'Rice');
    await addLog(MINE, WRITER, '2025-03-10', 'Lunch', F1, 100);
    for (const id of ['all', '../all', 'mine']) {
      const result = await tool(writeToken, 'delete_log_item', { id });
      expect(result.isError).toBe(true);
    }
    const logged = await tool(writeToken, 'log_food', { foodId: 'all', date: '2025-03-10', mealType: 'Lunch' });
    expect(logged.isError).toBe(true);
    const count = await env.DB.prepare('SELECT COUNT(*) AS n FROM log_items').first<number>('n');
    expect(count).toBe(1);
  });

  it('A の体組成と統計は B に見えない', async () => {
    await env.DB.prepare(
      `INSERT INTO body_measurements (id, user_id, source_date, measured_at, weight_kg) VALUES ('m1', ?, '2025-03-10', '2025-03-09T22:00:00Z', 70.5)`,
    ).bind(WRITER).run();
    const mine = (await tool(writeToken, 'get_body_measurements', { from: '2025-03-01', to: '2025-03-31' })).structuredContent;
    expect(mine.measurements).toEqual([
      { id: 'm1', sourceDate: '2025-03-10', measuredAt: '2025-03-09T22:00:00Z', weightKg: 70.5 },
    ]);
    const theirs = (await tool(otherToken, 'get_body_measurements', { from: '2025-03-01', to: '2025-03-31' })).structuredContent;
    expect(theirs.measurements).toEqual([]);
    const stats = (await tool(otherToken, 'get_stats', { from: '2025-03-01', to: '2025-03-31' })).structuredContent;
    expect(stats.days).toEqual([]);
  });
});

describe('get_stats', () => {
  it('日ごとの栄養合計と体組成の平均を返し、93日を超える期間は断る', async () => {
    await addFood(F1, 'Rice', { calories: 100, portionSize: 100 });
    await addLog(L1, READER, '2025-03-10', 'Lunch', F1, 200);
    await addLog(L2, READER, '2025-03-10', 'Dinner', F1, 100);
    await env.DB.prepare(
      `INSERT INTO body_measurements (id, user_id, source_date, measured_at, weight_kg) VALUES ('m1', ?, '2025-03-11', '2025-03-11T01:00:00Z', 71)`,
    ).bind(READER).run();

    const { days } = (await tool(readToken, 'get_stats', { from: '2025-03-01', to: '2025-03-31' })).structuredContent;
    expect(days).toEqual([
      { date: '2025-03-10', nutrients: expect.objectContaining({ calories: 300 }), body: {} },
      { date: '2025-03-11', nutrients: null, body: { weightKg: 71 } },
    ]);

    const tooLong = await tool(readToken, 'get_stats', { from: '2025-01-01', to: '2025-06-01' });
    expect(tooLong.isError).toBe(true);
    expect(tooLong.content[0].text).toContain('93');
    const reversed = await tool(readToken, 'get_stats', { from: '2025-03-02', to: '2025-03-01' });
    expect(reversed.isError).toBe(true);
  });
});
