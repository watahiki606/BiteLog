/// <reference types="@cloudflare/vitest-pool-workers" />
// 食品の一覧と検索が、食品マスタを全部読んで絞ったときと同じ食品を同じ順で返すことを確かめる。
// expected は全部読んで絞る素直な SQL で、返すべき結果の定義として持つ
import { env } from 'cloudflare:test';
import { describe, it, expect, beforeAll } from 'vitest';
import { issueSessionJwt } from '../middleware/auth';
import { applySchema } from '../test/schema';
import { COMPOSITION_CREATOR, compositionWordsFor } from '../lib/composition';
import app from '../index';

const ME = 'user-a';
// 使ったことのある食品が1つも無い人。一覧の先頭から、自分の食品・ほかの人の食品・国の一覧の順で並ぶ
const NEWCOMER = 'user-c';

function reference(user: string, q: string, onlyMine: boolean): { where: string; binds: string[] } {
  const contains = (column: string) => `instr(lower(${column}), lower(?)) > 0`;
  const conditions: string[] = [];
  const binds: string[] = [];
  for (const word of q.split(/\s+/).filter(Boolean)) {
    const alternatives = [`${contains('fm.brand_name')} OR ${contains('fm.product_name')}`];
    binds.push(word, word);
    const composition = compositionWordsFor(word);
    if (composition) {
      alternatives.push(composition.map(() => contains('fm.product_name')).join(' AND '));
      binds.push(...composition);
    }
    conditions.push(`(${alternatives.map((a) => `(${a})`).join(' OR ')})`);
  }
  if (onlyMine) {
    conditions.push('fm.created_by = ?');
    binds.push(user);
  }
  return { where: conditions.length ? `WHERE ${conditions.join(' AND ')}` : '', binds };
}

async function expected(user: string, q: string, limit: number, offset: number, onlyMine: boolean) {
  const { where, binds } = reference(user, q, onlyMine);
  const { results } = await env.DB.prepare(
    `SELECT fm.id, COALESCE(ufs.usage_count, 0) AS usage_count FROM food_masters fm
     LEFT JOIN user_food_stats ufs ON ufs.food_master_id = fm.id AND ufs.user_id = ? ${where}
     ORDER BY usage_count DESC, ufs.last_used_date DESC,
       fm.created_by = ? DESC,
       fm.created_by = '${COMPOSITION_CREATOR}',
       CASE WHEN fm.created_by = '${COMPOSITION_CREATOR}' THEN length(fm.product_name) END,
       fm.product_name, fm.id
     LIMIT ? OFFSET ?`
  ).bind(user, ...binds, user, limit, offset).all<{ id: string }>();
  const count = await env.DB.prepare(`SELECT COUNT(*) AS n FROM food_masters fm ${where}`)
    .bind(...binds).first<number>('n');
  return { ids: results.map((r) => r.id), total: count, hasMore: offset + results.length < (count ?? 0) };
}

async function actual(user: string, q: string, limit: number, offset: number, onlyMine: boolean) {
  const params = new URLSearchParams({ q, limit: String(limit), offset: String(offset), ...(onlyMine ? { onlyMine: 'true' } : {}) });
  const res = await app.request(`/api/food-masters?${params}`, {
    headers: { Authorization: `Bearer ${await issueSessionJwt(user, 'dev-and-test-secret')}` },
  }, env);
  expect(res.status).toBe(200);
  const body = await res.json<{ items: { id: string }[]; total: number; hasMore: boolean }>();
  return { ids: body.items.map((i) => i.id), total: body.total, hasMore: body.hasMore };
}

/** 毎回同じ並びになる乱数 */
function random(seed: number) {
  let s = seed;
  return () => (s = (s * 1103515245 + 12345) % 2147483648) / 2147483648;
}

// 同じ字が名前に何度も出るもの、英字の大小、成分表の書き方、言い換えの元になる語、同じ名前の食品を混ぜる
const BRANDS = ['', '', 'ローソン', 'BiteLog', 'bitelog', '肉の店', 'Aa'];
const NAMES = [
  'ご飯', 'めし 精白米', '鶏むね肉', 'にわとり むね 皮なし', 'にわとり もも', '鶏肉と卵の丼', '卵焼き', '鶏卵 全卵 生',
  '肉肉ハンバーグ', 'サラダチキン', 'チキンサラダ', 'protein bar', 'PROTEIN Bar', 'プロテイン', 'ごはん大盛り',
  'うし かた 脂身つき', '牛肉の煮込み', 'のり', 'ののの', 'a', 'あ', 'サーモンアボカド', 'サーモン',
];
const COMPOSITION = ['こめ めし 精白米', 'にわとり 若どり むね 皮なし 生', 'にわとり 若どり もも', '鶏卵 全卵 生',
  'うし かた', 'ぶた ロース', 'のり', 'めし', 'とん汁', 'こめ 水稲めし'];
const WORDS = ['', '卵', '肉', '鶏', 'の', 'a', 'A', 'ご飯', 'ごはん', 'めし', '鶏むね肉', '鶏肉', 'にわとり', '牛', '豚',
  'サラダ', 'チキン', 'protein', 'PROTEIN', 'bitelog', 'サーモン', 'サーモンアボカド', 'にわとり むね', '鶏 むね',
  'サラダ チキン', 'の 肉', 'ローソン 卵', '存在しない', 'ん'];

async function seed() {
  const next = random(7);
  const creators = [ME, 'user-b', NEWCOMER];
  const foods: D1PreparedStatement[] = [];
  let n = 0;
  const insert = (brand: string, name: string, createdBy: string) => {
    const id = `fm-${String(n++).padStart(3, '0')}`;
    foods.push(env.DB.prepare(
      `INSERT INTO food_masters (id, brand_name, product_name, unique_key, created_by) VALUES (?, ?, ?, ?, ?)`
    ).bind(id, brand, name, `${id}|${brand}|${name}`, createdBy));
    return id;
  };
  const ids: string[] = [];
  for (let i = 0; i < 240; i++) {
    ids.push(insert(BRANDS[Math.floor(next() * BRANDS.length)], NAMES[Math.floor(next() * NAMES.length)],
      creators[Math.floor(next() * creators.length)]));
  }
  for (const name of COMPOSITION) ids.push(insert('', name, COMPOSITION_CREATOR));
  await env.DB.batch(foods);

  // 回数の同じ食品、回数 0 で最後に使った日だけ残る食品、どちらも無い行を混ぜる
  const stats = ids.filter(() => next() < 0.3).map((id, i) => env.DB.prepare(
    `INSERT INTO user_food_stats (user_id, food_master_id, usage_count, last_used_date) VALUES (?, ?, ?, ?)`
  ).bind(ME, id, i % 4 === 0 ? 0 : 1 + Math.floor(next() * 3),
    i % 9 === 0 ? null : `2026-0${1 + Math.floor(next() * 3)}-01`));
  stats.push(env.DB.prepare(
    `INSERT INTO user_food_stats (user_id, food_master_id, usage_count, last_used_date) VALUES ('user-b', ?, 5, '2026-01-01')`
  ).bind(ids[0]));
  await env.DB.batch(stats);
}

// 2人 × 検索語 × ページで約700回呼ぶ。SELF.fetch では遅すぎるので app.request で呼び、並べて投げる
async function expectSameAsReference() {
  const cases = [ME, NEWCOMER].flatMap((user) => WORDS.flatMap((q) => [false, true].flatMap((onlyMine) =>
    [[20, 0], [20, 20], [7, 14], [50, 0], [500, 0], [20, 1000]].map(([limit, offset]) => ({ user, q, onlyMine, limit, offset })))));
  const mismatches = await Promise.all(cases.map(async ({ user, q, onlyMine, limit, offset }) => {
    const [want, got] = await Promise.all([expected(user, q, limit, offset, onlyMine), actual(user, q, limit, offset, onlyMine)]);
    return JSON.stringify(got) === JSON.stringify(want) ? null : `${user} q=${q} onlyMine=${onlyMine} ${limit}/${offset}`;
  }));
  expect(mismatches.filter(Boolean)).toEqual([]);
}

describe('GET /api/food-masters は、食品を全部読んで絞ったときと同じ結果を返す', () => {
  beforeAll(async () => {
    await applySchema(env.DB);
    await env.DB.batch([
      env.DB.prepare('DELETE FROM user_food_stats'),
      env.DB.prepare('DELETE FROM log_items'),
      env.DB.prepare('DELETE FROM food_masters'),
    ]);
    await seed();
  });

  it('検索語、自分の食品だけ、ページの位置を変えても、食品・並び・件数・続きの有無が同じ', async () => {
    await expectSameAsReference();
  }, 30_000);

  it('食品を足す、名前を変える、消すと、検索と件数もそれに合わせて変わる', async () => {
    await env.DB.batch([
      env.DB.prepare(`INSERT INTO food_masters (id, brand_name, product_name, unique_key, created_by)
        VALUES ('fm-new', '新しい店', '鶏むね肉のサラダ', 'new', ?)`).bind(ME),
      env.DB.prepare(`UPDATE food_masters SET product_name = 'のりの佃煮' WHERE id = 'fm-001'`),
      env.DB.prepare(`UPDATE food_masters SET brand_name = 'ローソン' WHERE id = 'fm-002'`),
      env.DB.prepare(`DELETE FROM food_masters WHERE id IN ('fm-003', 'fm-004')`),
    ]);
    await expectSameAsReference();
  }, 30_000);
});
