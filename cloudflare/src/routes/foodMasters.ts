import { Hono } from 'hono';
import type { Bindings, Variables, FoodMasterRow } from '../types';
import { foodMasterToResponse } from '../types';
import { authMiddleware } from '../middleware/auth';
import { nutrientsFromRow } from '../lib/nutrients';
import { FM_NUTRIENT_SELECT, hasInvalidSource, insertFoodMaster, nutrientUpdate, type FoodMasterInput } from '../lib/foodMasterSql';
import { COMPOSITION_CREATOR, compositionWordsFor } from '../lib/composition';

const FM_SELECT = `
  fm.id, fm.brand_name, fm.product_name, ${FM_NUTRIENT_SELECT},
  fm.portion_size, fm.portion_unit, fm.unique_key, fm.created_by,
  COALESCE(ufs.usage_count, 0) as usage_count,
  ufs.last_used_date,
  COALESCE(ufs.last_number_of_servings, 1.0) as last_number_of_servings`;

const FM_JOIN = `FROM food_masters fm
  LEFT JOIN user_food_stats ufs ON ufs.food_master_id = fm.id AND ufs.user_id = ?`;

type Candidates = { sql: string; binds: (string | number)[] };

/** 0009 の food_master_name_grams が持つ、名前の各文字から始まる部分の長さ */
const GRAM_LENGTH = 4;

/**
 * 検索語にあたりうる食品の id。名前の索引で、語の頭の4文字で始まる部分を持つ食品に絞る。
 * 語が名前に含まれるなら、その位置から始まる部分は必ず語の頭で始まるので、取りこぼさない。
 * 絞ったあとの判定は、呼ぶ側の条件をそのまま使う。
 * 語が複数なら一番長い語で絞る。長いほど当たる食品が少ない。
 * 言い換えのある語は、言い換えた語でも当たるので、言い換えた語のうち一番長い語でも絞って合わせる
 */
function searchCandidates(words: string[]): Candidates {
  const longest = (list: string[]) => list.reduce((a, b) => ([...b].length > [...a].length ? b : a));
  const word = longest(words);
  const composition = compositionWordsFor(word);
  const terms = composition ? [word, longest(composition)] : [word];
  return {
    sql: terms.map(() =>
      `SELECT food_master_id FROM food_master_name_grams
       WHERE gram >= substr(lower(?), 1, ${GRAM_LENGTH}) AND gram < substr(lower(?), 1, ${GRAM_LENGTH}) || char(1114111)`
    ).join(' UNION '),
    binds: terms.flatMap((t) => [t, t]),
  };
}

const USED = '(usage_count > 0 OR last_used_date IS NOT NULL)';
const USAGE_ORDER = 'usage_count DESC, last_used_date DESC';

/**
 * 検索語の無い一覧で、先頭から count 件に入りうる食品の id。
 * 並び順は、使ったことのある食品のあと、使っていない食品を自分の食品、ほかの人の食品、国の一覧の順に並べる。
 * 使ったことのある食品は、回数と最後に使った日の順で count 件目までと、count 件目と回数も日も同じ食品を入れる。
 * 同じ回数と日の食品は、作った人と名前で並ぶので、どれが前に来るかはここでは決められない。
 * 区分ごとの食品は、使ったかどうかを問わず名前の順に count 件入れる。そのうち使った食品が k 件なら、
 * 使っていない食品のうち名前の順で前の count - k 件が入る。一覧に要るのは、使った食品の数を count から引いた分だけなので足りる
 */
function listCandidates(userId: string, onlyMine: boolean, count: number): Candidates {
  // 自分の食品だけなら、ほかの人の食品を count 件に数えない
  const mine = (alias: string) => onlyMine
    ? ` AND EXISTS (SELECT 1 FROM food_masters m WHERE m.id = ${alias}.food_master_id AND m.created_by = ?)`
    : '';
  const mineBinds = onlyMine ? [userId] : [];
  const used: Candidates = {
    sql: `SELECT food_master_id FROM (SELECT s.food_master_id FROM user_food_stats s
        WHERE s.user_id = ? AND ${USED}${mine('s')} ORDER BY ${USAGE_ORDER} LIMIT ?)
      UNION ALL
      SELECT u.food_master_id FROM user_food_stats u
      JOIN (SELECT s.usage_count, s.last_used_date FROM user_food_stats s
        WHERE s.user_id = ? AND ${USED}${mine('s')} ORDER BY ${USAGE_ORDER} LIMIT 1 OFFSET ?) edge
        ON u.usage_count = edge.usage_count AND u.last_used_date IS edge.last_used_date
      WHERE u.user_id = ?`,
    binds: [userId, ...mineBinds, count, userId, ...mineBinds, count - 1, userId],
  };
  const byName = (filter: Candidates, order: string): Candidates => ({
    sql: `SELECT id FROM (SELECT fm.id FROM food_masters fm WHERE ${filter.sql} ORDER BY ${order} LIMIT ?)`,
    binds: [...filter.binds, count],
  });
  const parts = [
    used,
    byName({ sql: 'fm.created_by = ?', binds: [userId] }, 'fm.product_name, fm.id'),
    ...(onlyMine ? [] : [
      byName({ sql: `fm.created_by <> ? AND fm.created_by <> '${COMPOSITION_CREATOR}'`, binds: [userId] },
        'fm.product_name, fm.id'),
      byName({ sql: `fm.created_by = '${COMPOSITION_CREATOR}'`, binds: [] },
        'length(fm.product_name), fm.product_name, fm.id'),
    ]),
  ];
  return { sql: parts.map((p) => p.sql).join(' UNION ALL '), binds: parts.flatMap((p) => p.binds) };
}

const foodMasters = new Hono<{ Bindings: Bindings; Variables: Variables }>()
  .use('*', authMiddleware)
  .get('/', async (c) => {
    const userId = c.get('userId');
    const q = c.req.query('q') ?? '';
    const limit = Math.min(parseInt(c.req.query('limit') ?? '20'), 500);
    const offset = parseInt(c.req.query('offset') ?? '0');
    const onlyMine = c.req.query('onlyMine') === 'true';

    // 「スシロー サーモン」のように店名と品名を並べて探せるよう、語ごとにブランド名か商品名に含まれることを求める
    const words = q.split(/\s+/).filter(Boolean);
    const conditions: string[] = [];
    const binds: string[] = [];
    // LIKE は D1 でパターン長に上限があり、長い商品名で探すと SQL がエラーになる。
    // instr なら長さの上限が無い。lower で英字の大文字小文字を区別しない点は LIKE と同じにする
    const contains = (column: string) => `instr(lower(${column}), lower(?)) > 0`;
    for (const word of words) {
      const alternatives = [`${contains('fm.brand_name')} OR ${contains('fm.product_name')}`];
      binds.push(word, word);
      // 国の一覧の食品は「めし」「にわとり」のように書くので、「ご飯」「鶏むね肉」は言い換えた語でも探す
      const composition = compositionWordsFor(word);
      if (composition) {
        alternatives.push(composition.map(() => contains('fm.product_name')).join(' AND '));
        binds.push(...composition);
      }
      conditions.push(`(${alternatives.map((a) => `(${a})`).join(' OR ')})`);
    }
    if (onlyMine) {
      // 頭の + で、この条件をインデックスに使わせない。使うと自分の食品を全部読み、候補で絞る意味が無くなる
      conditions.push('+fm.created_by = ?');
      binds.push(userId);
    }
    // 食品を全部読まないよう、先に候補の id を決めてから条件で絞る
    const candidates = words.length > 0
      ? searchCandidates(words)
      : listCandidates(userId, onlyMine, offset + limit);
    const where = `WHERE ${['fm.id IN candidate', ...conditions].join(' AND ')}`;
    const withCandidates = `WITH candidate(id) AS (${candidates.sql})`;

    const [dataResult, countResult] = await Promise.all([
      // 使ったことのある食品、自分の食品、ほかの人の食品、国の一覧の食品の順。
      // 国の一覧は 2,538 食品あり、前に出すと自分の食品が埋もれる。一覧の中では名前の短いものほど一般的な食品なので先に出す。
      // 同じ順位の食品も並びを決めておく。決めないと、ページを送ったときに同じ食品が二度出たり抜けたりする
      c.env.DB.prepare(
        `${withCandidates} SELECT ${FM_SELECT} ${FM_JOIN} ${where}
         ORDER BY usage_count DESC, ufs.last_used_date DESC,
           fm.created_by = ? DESC,
           fm.created_by = '${COMPOSITION_CREATOR}',
           CASE WHEN fm.created_by = '${COMPOSITION_CREATOR}' THEN length(fm.product_name) END,
           fm.product_name, fm.id
         LIMIT ? OFFSET ?`
      ).bind(...candidates.binds, userId, ...binds, userId, limit, offset).all<FoodMasterRow>(),
      words.length > 0
        ? c.env.DB.prepare(
          `${withCandidates} SELECT COUNT(*) as count FROM food_masters fm ${where}`
        ).bind(...candidates.binds, ...binds).first<{ count: number }>()
        : c.env.DB.prepare(
          `SELECT COALESCE(SUM(food_count), 0) as count FROM food_master_counts${onlyMine ? ' WHERE created_by = ?' : ''}`
        ).bind(...(onlyMine ? [userId] : [])).first<{ count: number }>(),
    ]);
    const rows = dataResult.results;
    const total = countResult?.count ?? 0;

    const isAdmin = c.get('isAdmin');
    return c.json({
      items: rows.map(r => ({
        ...foodMasterToResponse(r),
        isMine: r.created_by === userId,
        ...(isAdmin ? { createdBy: r.created_by } : {}),
      })),
      total,
      hasMore: offset + rows.length < total,
    });
  })
  .get('/:id', async (c) => {
    const userId = c.get('userId');
    const row = await c.env.DB.prepare(
      `SELECT ${FM_SELECT} ${FM_JOIN} WHERE fm.id = ?`
    ).bind(userId, c.req.param('id')).first<FoodMasterRow>();

    if (!row) return c.json({ error: 'Not found' }, 404);
    return c.json(foodMasterToResponse(row));
  })
  .post('/', async (c) => {
    const userId = c.get('userId');
    // 公開中の古い版のアプリは、成分表の食材 components を送ってくることがある。読まずに捨てる
    const body = await c.req.json<FoodMasterInput & { onConflict?: 'reject' }>();
    if (hasInvalidSource(body)) return c.json({ error: 'Invalid nutrientSource' }, 400);

    await insertFoodMaster(c.env.DB, body, userId).run();

    const row = await c.env.DB.prepare(
      `SELECT ${FM_SELECT} ${FM_JOIN} WHERE fm.unique_key = ?`
    ).bind(userId, body.uniqueKey).first<FoodMasterRow>();
    const existing = foodMasterToResponse(row!);

    // 別の食品を返すと、呼ぶ側は送った値で作れたと思い込み、その値で記録してしまう。
    // 既存の食品の値を書き換えるとそれを参照する他の人の記録まで変わるので、上書きもしない。
    // 同じ id なら送り直しなので、作れたものとして返す。
    // 409 は onConflict: 'reject' を送ってきたときだけ返す。公開中の古い版のアプリは
    // 409 を扱えず、名前が重なった食品を保存できなくなるため、印が無ければ既存の食品を返す。
    const isAnotherFood = existing.id.toLowerCase() !== body.id.toLowerCase();
    if (body.onConflict === 'reject' && isAnotherFood) {
      return c.json({ error: 'A food with the same brand, name and unit already exists', existing }, 409);
    }
    return c.json(existing, 201);
  })
  .post('/batch', async (c) => {
    const userId = c.get('userId');
    const body = await c.req.json<{ items: FoodMasterInput[] }>();
    if (body.items.some(hasInvalidSource)) return c.json({ error: 'Invalid nutrientSource' }, 400);

    const statements = body.items.map(item => insertFoodMaster(c.env.DB, item, userId));

    const results = await c.env.DB.batch(statements);
    const created = results.filter(r => r.meta.changes > 0).length;
    return c.json({ created, skipped: results.length - created, errors: 0 });
  })
  .put('/:id', async (c) => {
    const userId = c.get('userId');
    const isAdmin = c.get('isAdmin');

    const existing = await c.env.DB.prepare(
      `SELECT created_by FROM food_masters WHERE id = ?`
    ).bind(c.req.param('id')).first<{ created_by: string | null }>();

    if (!existing) return c.json({ error: 'Not found' }, 404);
    if (!isAdmin && existing.created_by !== userId) {
      return c.json({ error: 'Forbidden' }, 403);
    }

    // 作るときと同じく、古い版のアプリが送る components は読まずに捨てる
    const body = await c.req.json<Partial<FoodMasterInput>>();
    if (hasInvalidSource(body)) return c.json({ error: 'Invalid nutrientSource' }, 400);
    const nutrients = nutrientUpdate(body);

    await c.env.DB.prepare(
      `UPDATE food_masters SET
        brand_name = COALESCE(?, brand_name),
        product_name = COALESCE(?, product_name),
        ${nutrients.sql.join(',\n        ')},
        portion_size = COALESCE(?, portion_size),
        portion_unit = COALESCE(?, portion_unit)
       WHERE id = ?`
    ).bind(
      body.brandName ?? null, body.productName ?? null, ...nutrients.binds,
      body.portionSize ?? null, body.portionUnit ?? null,
      c.req.param('id')
    ).run();

    const row = await c.env.DB.prepare(
      `SELECT ${FM_SELECT} ${FM_JOIN} WHERE fm.id = ?`
    ).bind(userId, c.req.param('id')).first<FoodMasterRow>();

    if (!row) return c.json({ error: 'Not found' }, 404);
    return c.json(foodMasterToResponse(row));
  })
  .delete('/all', async (c) => {
    if (!c.get('isAdmin')) return c.json({ error: 'Forbidden' }, 403);
    await c.env.DB.prepare(`DELETE FROM food_masters`).run();
    return c.json({ ok: true });
  })
  .delete('/:id', async (c) => {
    const id = c.req.param('id');

    const existing = await c.env.DB.prepare(
      `SELECT created_by FROM food_masters WHERE id = ?`
    ).bind(id).first<{ created_by: string | null }>();

    if (!existing) return c.json({ ok: true });
    if (!c.get('isAdmin') && existing.created_by !== c.get('userId')) {
      return c.json({ error: 'Forbidden' }, 403);
    }

    const { results: relatedLogs } = await c.env.DB.prepare(
      `SELECT li.*, fm.brand_name, fm.product_name, ${FM_NUTRIENT_SELECT},
              fm.portion_size, fm.portion_unit
       FROM log_items li
       JOIN food_masters fm ON fm.id = li.food_master_id
       WHERE li.food_master_id = ? AND li.is_master_deleted = 0`
    ).bind(id).all<any>();

    // 記録の数だけ文を出しても、batch なら1回のクエリと数える。無料プランは1回の呼び出しで50回まで
    await c.env.DB.batch([
      ...relatedLogs.map((log) => c.env.DB.prepare(
        `UPDATE log_items SET nutrition_snapshot_json = ?, is_master_deleted = 1, food_master_id = NULL WHERE id = ?`
      ).bind(JSON.stringify({
        brandName: log.brand_name,
        productName: log.product_name,
        ...nutrientsFromRow(log),
        portionSize: log.portion_size,
        portionUnit: log.portion_unit,
      }), log.id)),
      c.env.DB.prepare(`DELETE FROM food_masters WHERE id = ?`).bind(id),
    ]);
    return c.json({ ok: true });
  });

export default foodMasters;
