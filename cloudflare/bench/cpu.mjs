// Worker の JS が1リクエストで使う CPU 時間を、ルートごとに手元で測る。
// 無料プランは1リクエストあたり CPU 10ms が上限なので、どのルートのどの処理がそこに近づくかを知りたい。
//
//   node bench/cpu.mjs setup --data <食品マスタの JSONL> [--work <作業フォルダ>]
//   node bench/cpu.mjs run [--reps 5] [--only <名前の一部>] [--work <作業フォルダ>]
//   node bench/cpu.mjs profile <シナリオ名> [--warm 200] [--work <作業フォルダ>]
//
// setup は wrangler deploy --dry-run でバンドルを作り（デプロイはしない）、node:sqlite の DB とリクエストの材料を作る。
// run はシナリオごとに新しい Node プロセスを立て、バンドルの評価、最初の1回（コールド）、そのあとの繰り返し（温まったあと）を測る。
// profile は1つのシナリオで、測る区間だけ V8 のプロファイラを動かし、自分の時間の長い関数を元のソースのファイル名と並べて出す。
//
// なぜこの方法か
// - wrangler dev（workerd）の中では、リクエストごとの CPU 時間を取り出せない。Node で同じバンドルを動かし、
//   process.threadCpuUsage() でメインスレッドの CPU 時間を取る。workerd も isolate のスレッドの CPU 時間で数える。
// - 本番の D1 のクエリは別のプロセスで動くので、Worker の CPU に入らない。ここでは env.DB を node:sqlite の上の薄い shim にし、
//   SQLite が動いた分の CPU を差し引く。
// - 差し引かない部分は、workerd に入っている D1 のクライアント（cloudflare-internal:d1-api）と同じ処理にした。
//   クエリを JSON.stringify して送り、応答の本文を JSON.parse し、{ columns, rows } を行ごとに Object.fromEntries でオブジェクトにする。
//   この組み立ては本番でも Worker の CPU に入り、返す行数に比例する。
// - Node が後から読み込む内部の JS（undici の Request/Response、WebCrypto の JS 部分）は、workerd では C++ で最初から入っている。
//   そのぶんをコールドに数えないよう、測る前に Node の側だけ温める（prewarm）。バンドルのコードは温めない。
// - トークンは node:crypto の createHmac/createSign で作る。jose や crypto.subtle で作ると、測る側の WebCrypto が温まってしまう。
// - OpenAI と Google/Apple の鍵の取得は globalThis.fetch を差し替えて固定の応答を返す。相手の側の処理は差し引く。
import { spawnSync } from 'node:child_process';
import { constants, copyFileSync, existsSync, mkdirSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { createHash, createHmac, createSign, generateKeyPairSync, randomBytes } from 'node:crypto';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import nodeProcess from 'node:process';
import { pathToFileURL } from 'node:url';
import { parseArgs } from 'node:util';
import { DatabaseSync } from 'node:sqlite';
import { Session } from 'node:inspector';

const ROOT = new URL('..', import.meta.url).pathname; // cloudflare/
const SELF = new URL(import.meta.url).pathname;

const { values: args, positionals } = parseArgs({
  allowPositionals: true,
  options: {
    data: { type: 'string' },
    work: { type: 'string', default: join(tmpdir(), 'bitelog-cpu-bench') },
    reps: { type: 'string', default: '5' },
    only: { type: 'string' },
    warm: { type: 'string' },
    // profile から child に渡す。測る区間だけ V8 のプロファイラを動かし、その結果をこのファイルに書く
    'profile-out': { type: 'string' },
    'no-prewarm': { type: 'boolean', default: false },
    // 差し引きの確かめ。D1 の側で1回の呼び出しごとにこの ms だけ空回りする。測った値が変わらなければ差し引けている
    'control-spin': { type: 'string', default: '0' },
  },
});
const WORK = args.work;
// wrangler は main のファイル名でバンドルを書き出す
const BUNDLE_NAME = readFileSync(join(ROOT, 'wrangler.toml'), 'utf8')
  .match(/^main\s*=\s*"src\/(.+)\.ts"/m)[1] + '.js';
const paths = {
  bundle: join(WORK, 'bundle', BUNDLE_NAME),
  workersStub: join(WORK, 'cloudflare-workers.mjs'),
  db: join(WORK, 'bench.sqlite'),
  fixtures: join(WORK, 'fixtures'),
  tmp: join(WORK, 'tmp'),
  empty: join(WORK, 'empty.mjs'),
};

const SECRET = 'bench-secret';
const ME = 'user-1';
const GOOGLE_CLIENT_ID = 'bench-google-client';
const COMPOSITION = 'composition';
// 本番と同じく、API を呼ぶホスト（H）と AI 接続の入口のホストを分ける
const PUBLIC_ORIGIN = 'https://bitelog-web.bench.local';

// ---------------------------------------------------------------------------
// 共通

/** メインスレッドの CPU 時間（マイクロ秒）。バンドルが globalThis.process を差し替えるので node:process から取る */
const cpu = () => {
  const u = nodeProcess.threadCpuUsage();
  return u.user + u.system;
};

/** 毎回同じ並びになる乱数 */
function random(seed) {
  let s = seed;
  return () => ((s = (s * 1103515245 + 12345) % 2147483648) / 2147483648);
}

const b64url = (buf) => Buffer.from(buf).toString('base64url');

/** src/middleware/auth.ts の issueSessionJwt と同じ形の HS256 トークン */
function sessionJwt(sub) {
  const now = Math.floor(Date.now() / 1000);
  const head = b64url(JSON.stringify({ alg: 'HS256' }));
  const body = b64url(JSON.stringify({ sub, iat: now, exp: now + 30 * 86400 }));
  const sig = createHmac('sha256', SECRET).update(`${head}.${body}`).digest('base64url');
  return `${head}.${body}.${sig}`;
}

const median = (xs) => {
  const s = [...xs].sort((a, b) => a - b);
  const m = s.length >> 1;
  return s.length % 2 ? s[m] : (s[m - 1] + s[m]) / 2;
};
const quantile = (xs, q) => [...xs].sort((a, b) => a - b)[Math.min(xs.length - 1, Math.floor(q * xs.length))];

// ---------------------------------------------------------------------------
// setup: バンドル、DB、リクエストの材料

function pseudonymize(rows) {
  // 作った人の id を、食品の多い順に shared-0, user-1, user-2 … へ置き換える（bench/run.mjs と同じ）。国の一覧はそのまま
  const counts = new Map();
  for (const r of rows) if (r.created_by !== COMPOSITION) counts.set(r.created_by, (counts.get(r.created_by) ?? 0) + 1);
  const names = new Map([...counts].sort((a, b) => b[1] - a[1]).map(([id], i) => [id, i === 0 ? 'shared-0' : `user-${i}`]));
  return rows.map((r) => ({ ...r, created_by: names.get(r.created_by) ?? r.created_by }));
}

const dayString = (start, offset) => new Date(start + offset * 86400000).toISOString().slice(0, 10);

function setup() {
  if (!args.data) throw new Error('--data <食品マスタの JSONL> が要る');
  rmSync(WORK, { recursive: true, force: true });
  mkdirSync(paths.fixtures, { recursive: true });
  writeFileSync(paths.empty, 'export {};\n');

  // デプロイはしない。--dry-run でバンドルを書き出すだけ
  const build = spawnSync('npx', ['wrangler', 'deploy', '--dry-run', '--outdir', join(WORK, 'bundle')],
    { cwd: ROOT, encoding: 'utf8' });
  if (build.status !== 0) throw new Error(`bundle: ${build.stderr}${build.stdout}`);
  // Node は cloudflare:workers を読めない。バンドルが使う WorkerEntrypoint だけを workerd と同じ形で置く
  writeFileSync(paths.workersStub, 'export class WorkerEntrypoint { constructor(ctx, env) { this.ctx = ctx; this.env = env; } }\n');
  writeFileSync(paths.bundle, readFileSync(paths.bundle, 'utf8')
    .replaceAll('from "cloudflare:workers"', `from ${JSON.stringify(pathToFileURL(paths.workersStub).href)}`));

  const nutrients = JSON.parse(readFileSync(join(ROOT, '..', 'shared', 'nutrients.json'), 'utf8'));
  const foods = pseudonymize(readFileSync(args.data, 'utf8').trim().split('\n').map((l) => JSON.parse(l)));

  const db = new DatabaseSync(paths.db);
  db.exec(readFileSync(join(ROOT, 'schema.sql'), 'utf8'));
  // schema.sql には 0009 の索引とトリガーが既に入っている。0009 を流しても IF NOT EXISTS で何も起きない
  db.exec(readFileSync(join(ROOT, 'migrations', '0009_food_master_search_index.sql'), 'utf8'));
  const columns = Object.keys(foods[0]);
  const insertFood = db.prepare(`INSERT INTO food_masters (${columns.join(', ')}) VALUES (${columns.map(() => '?').join(', ')})`);
  db.exec('BEGIN');
  for (const f of foods) insertFood.run(...columns.map((c) => f[c] ?? null));
  db.exec('COMMIT');

  // 合成データ: ME の記録を約3年分（1日 6〜12 品、約1万行）、体組成を約5,000行
  const next = random(7);
  const comp = foods.filter((f) => f.created_by === COMPOSITION);
  const others = foods.filter((f) => f.created_by !== COMPOSITION);
  const used = [];
  for (let i = 0; i < 240; i++) used.push(others[Math.floor(next() * others.length)]);
  for (let i = 0; i < 60; i++) used.push(comp[Math.floor(next() * comp.length)]);
  const start = Date.UTC(2023, 11, 10);
  const DAYS = 1096; // 2023-12-10 〜 2026-12-09
  const meals = ['Breakfast', 'Lunch', 'Dinner', 'Snack'];
  const insertLog = db.prepare(`INSERT INTO log_items (id, user_id, timestamp, log_date, meal_type, number_of_servings,
    food_master_id, nutrition_snapshot_json, is_master_deleted) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)`);
  const snapshotOf = (f) => {
    const s = { brandName: f.brand_name, productName: f.product_name, portionSize: f.portion_size, portionUnit: f.portion_unit };
    for (const n of nutrients) if (f[n.column] !== null && f[n.column] !== undefined) s[n.id] = f[n.column];
    return s;
  };
  let logs = 0;
  db.exec('BEGIN');
  for (let d = 0; d < DAYS; d++) {
    const date = dayString(start, d);
    const count = 6 + Math.floor(next() * 7);
    for (let k = 0; k < count; k++) {
      const f = used[Math.floor(next() * used.length)];
      const meal = meals[Math.min(3, Math.floor(k / 3))];
      const ts = `${date}T${String(7 + k).padStart(2, '0')}:${String(Math.floor(next() * 60)).padStart(2, '0')}:00.000Z`;
      const servings = Math.round(f.portion_size * (0.5 + next() * 1.5) * 10) / 10 || 1;
      const deleted = next() < 0.03;
      insertLog.run(`log-${d}-${k}`, ME, ts, date, meal, servings, deleted ? null : f.id,
        deleted ? JSON.stringify(snapshotOf(f)) : null, deleted ? 1 : 0);
      logs++;
    }
  }
  db.exec('COMMIT');
  db.exec(`INSERT INTO user_food_stats (user_id, food_master_id, usage_count, last_used_date, last_number_of_servings)
    SELECT user_id, food_master_id, COUNT(*), replace(substr(MAX(timestamp), 1, 19), 'T', ' '), MAX(number_of_servings)
    FROM log_items WHERE food_master_id IS NOT NULL GROUP BY user_id, food_master_id`);

  const BODY_ROWS = 5000;
  const insertBody = db.prepare(`INSERT INTO body_measurements (id, user_id, source_date, measured_at, measurement_date_raw,
    measurement_time_raw, measurement_index, item_count, input_method, weight_kg, body_fat_percent, muscle_mass_kg,
    muscle_score, visceral_fat_level, basal_metabolism_kcal, metabolic_age, bone_mass_kg, body_water_percent, page_url)
    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`);
  const bodyRow = (i) => {
    const d = Math.floor((i * DAYS) / BODY_ROWS);
    const minute = (i % 5) * 180 + Math.floor(next() * 60); // 1日に何度も乗る
    const at = new Date(start + d * 86400000 - 9 * 3600000 + minute * 60000); // JST の朝から
    const local = new Date(at.getTime() + 9 * 3600000).toISOString();
    return {
      sourceDate: local.slice(0, 10), measuredAt: at.toISOString(),
      measurementDateRaw: `${local.slice(0, 4)}年${local.slice(5, 7)}月${local.slice(8, 10)}日`, measurementTimeRaw: local.slice(11, 16),
      measurementIndex: (i % 5) + 1, itemCount: 9, inputMethod: '対応機器データ',
      weightKg: +(70 + next() * 5).toFixed(2), bodyFatPercent: +(15 + next() * 5).toFixed(1), muscleMassKg: +(55 + next() * 3).toFixed(2),
      muscleScore: Math.floor(next() * 5) - 2, visceralFatLevel: +(5 + next() * 3).toFixed(1), basalMetabolismKcal: 1600 + Math.floor(next() * 100),
      metabolicAge: 30 + Math.floor(next() * 10), boneMassKg: +(2.8 + next() * 0.3).toFixed(2), bodyWaterPercent: +(55 + next() * 3).toFixed(1),
      pageUrl: 'https://example.com/health',
    };
  };
  const bodyFields = ['sourceDate', 'measuredAt', 'measurementDateRaw', 'measurementTimeRaw', 'measurementIndex', 'itemCount',
    'inputMethod', 'weightKg', 'bodyFatPercent', 'muscleMassKg', 'muscleScore', 'visceralFatLevel', 'basalMetabolismKcal',
    'metabolicAge', 'boneMassKg', 'bodyWaterPercent', 'pageUrl'];
  db.exec('BEGIN');
  for (let i = 0; i < BODY_ROWS; i++) {
    const r = bodyRow(i);
    insertBody.run(`bm-${i}`, ME, ...bodyFields.map((f) => r[f]));
  }
  db.exec('COMMIT');
  db.exec('ANALYZE');

  // 体組成の取り込み: 同じ形の CSV を別の期間で5,000行
  const bodyCsv = [bodyFields.join(',')];
  for (let i = 0; i < BODY_ROWS; i++) {
    const r = bodyRow(i);
    bodyCsv.push(bodyFields.map((f) => r[f]).join(','));
  }
  writeFileSync(join(paths.fixtures, 'body-5000.csv'), bodyCsv.join('\n'));
  for (const n of [200, 400]) writeFileSync(join(paths.fixtures, `body-${n}.csv`), bodyCsv.slice(0, n + 1).join('\n'));

  // 記録の CSV: アプリの書き出しと同じ見出し（基本の列のあとに、あとから足した栄養素の列）。食品は600種類
  const added = nutrients.filter((n) => !n.core);
  const header = 'date,meal_type,brand_name,product_name,calories,carbs,dietary_fiber,fat,protein,portion_amount,portion_unit'
    + added.map((n) => `,${n.column}`).join('');
  const esc = (v) => (/[",\n]/.test(v) ? `"${v.replaceAll('"', '""')}"` : v);
  const csvFoods = [];
  for (let i = 0; i < 600; i++) csvFoods.push(foods[Math.floor(next() * foods.length)]);
  for (const size of [50, 100, 200, 1000, 3000, 10000]) {
    const lines = [header];
    for (let i = 0; i < size; i++) {
      const f = csvFoods[i % csvFoods.length];
      const date = dayString(start, Math.floor((i * DAYS) / size));
      lines.push([date, meals[i % 4], esc(f.brand_name), esc(f.product_name), f.calories, f.net_carbs + f.dietary_fiber,
        f.dietary_fiber, f.fat, f.protein, f.portion_size, esc(f.portion_unit)].join(',')
        + added.map((n) => `,${f[n.column] ?? ''}`).join(''));
    }
    writeFileSync(join(paths.fixtures, `log-${size}.csv`), lines.join('\n'));
  }

  // 写真の解析: OpenAI の固定の応答。食材は成分表の食品番号から5つ
  const labelIds = nutrients.filter((n) => !n.core && !n.detail).map((n) => n.id);
  const numbers = comp.slice(0, 200).filter((_, i) => i % 40 === 0).map((f) => f.nutrient_source_ref);
  const parsed = (named) => ({
    productName: '親子丼（並盛）', calories: 680, protein: 28, fat: 18, sugar: 95, dietaryFiber: 3,
    ...Object.fromEntries(labelIds.map((id) => [id, null])),
    portion: 1, portionUnit: '人前', confidence: 'medium',
    components: numbers.map((foodNumber, i) => ({ foodNumber, grams: 50 + i * 30 })),
    ...(named ? { basis: 'official', sourceUrl: 'https://example.com/menu/0' } : { menuGuess: '' }),
  });
  const openai = (named) => ({
    id: 'resp_bench', object: 'response', model: 'gpt-6-luna',
    output: [
      ...(named ? [{ type: 'web_search_call', action: { sources: Array.from({ length: 10 }, (_, i) => ({ url: `https://example.com/menu/${i}` })) } }] : []),
      { type: 'message', role: 'assistant', content: [{ type: 'output_text', text: JSON.stringify(parsed(named)) }] },
    ],
    usage: { input_tokens: 30000, output_tokens: 400 },
  });
  writeFileSync(join(paths.fixtures, 'openai-photo.json'), JSON.stringify(openai(false)));
  writeFileSync(join(paths.fixtures, 'openai-named.json'), JSON.stringify(openai(true)));
  // 画像の base64。中身は乱数で、大きさだけを本物に合わせる（今のアプリの1536pxで約0.5MB、古いアプリの3072pxで約2MB）
  for (const [name, chars] of [['100k', 100_000], ['500k', 500_000], ['2m', 2_000_000]]) {
    writeFileSync(join(paths.fixtures, `image-${name}.b64`), randomBytes(Math.ceil((chars * 3) / 4)).toString('base64').slice(0, chars));
  }

  console.log(`setup: foods ${foods.length}, log_items ${logs}, body_measurements ${BODY_ROWS}, -> ${WORK}`);
}

// ---------------------------------------------------------------------------
// D1 の shim。workerd の cloudflare-internal:d1-api のクライアント側をそのまま写し、サーバー側だけ node:sqlite で動かす

let excludedUs = 0;
/** 本番では Worker の外で動く処理。使った CPU を excludedUs に積み、あとで差し引く */
function outside(fn) {
  const t = cpu();
  try {
    return fn();
  } finally {
    excludedUs += cpu() - t;
  }
}

const encoder = new TextEncoder();
const decoder = new TextDecoder();

/** D1 の側。SQLite で流して { columns, rows } の JSON を UTF-8 で返す。ここは本番では別プロセス */
function d1Server(db) {
  const cache = new Map();
  const statement = (sql) => {
    let s = cache.get(sql);
    if (!s) {
      s = db.prepare(sql);
      s.setReturnArrays(true);
      cache.set(sql, s);
    }
    return s;
  };
  const one = ({ sql, params }, format) => {
    try {
      const s = statement(sql);
      const meta = { served_by: 'bench', duration: 0, changes: 0, last_row_id: 0, changed_db: false, size_after: 0, rows_read: 0, rows_written: 0 };
      if (format === 'NONE' || s.columns().length === 0) {
        const r = s.run(...params);
        meta.changes = Number(r.changes);
        meta.last_row_id = Number(r.lastInsertRowid);
        meta.changed_db = meta.changes > 0;
        return format === 'NONE' ? { success: true, meta } : { success: true, meta, results: { columns: [], rows: [] } };
      }
      const rows = s.all(...params);
      return { success: true, meta, results: { columns: s.columns().map((c) => c.name), rows } };
    } catch (e) {
      return { success: false, error: String(e.message) };
    }
  };
  const spinUs = Number(args['control-spin']) * 1000;
  return (bytes, format) => {
    for (const t = cpu(); cpu() - t < spinUs;);
    const body = JSON.parse(decoder.decode(bytes));
    let answer;
    if (Array.isArray(body)) {
      db.exec('BEGIN');
      answer = body.map((q) => one(q, format));
      db.exec(answer.every((a) => a.success) ? 'COMMIT' : 'ROLLBACK');
    } else {
      answer = one(body, format);
    }
    return encoder.encode(JSON.stringify(answer));
  };
}

/** Worker の側。ここは本番でも Worker の CPU に入る。workerd の d1-api.ts と同じ処理 */
function d1Client(server) {
  const mapD1Result = (r) => (r.error ? { success: false, error: r.error } : { success: true, meta: r.meta, ...('results' in r ? { results: r.results } : {}) });
  const toArrayOfObjects = (response) => {
    if (!('results' in response)) return { ...response, results: [] };
    const results = response.results;
    if (Array.isArray(results)) return { ...response, results };
    const { rows, columns } = results;
    return { ...response, results: rows.map(function d1RowToObject(row) { return Object.fromEntries(row.map((cell, i) => [columns[i], cell])); }) };
  };
  const firstIfArray = (r) => (Array.isArray(r) ? r.at(0) : r);
  async function send(query, params, format) {
    const body = JSON.stringify(Array.isArray(query)
      ? query.map((s, i) => ({ sql: s, params: params[i] }))
      : { sql: query, params });
    const url = new URL('/query', 'http://d1');
    url.searchParams.set('resultsFormat', format);
    const sent = encoder.encode(body); // 本文を送り出すときの文字列からバイト列への変換
    const received = outside(() => server(sent, format));
    await null; // 本番ではここで D1 の応答を待つ
    const answer = (function d1ParseResponse() { return JSON.parse(decoder.decode(received)); })();
    const results = Array.isArray(answer) ? answer.map(mapD1Result) : mapD1Result(answer);
    const first = firstIfArray(results);
    if (!first.success) throw new Error(`D1_ERROR: ${first.error}`);
    return results;
  }
  class Statement {
    constructor(statement, params = []) {
      this.statement = statement;
      this.params = params;
    }
    bind(...values) {
      return new Statement(this.statement, values.map((r) => {
        const t = typeof r;
        if (t === 'number' || t === 'string') return r;
        if (t === 'boolean') return r ? 1 : 0;
        if (r == null) return r;
        throw new Error(`D1_TYPE_ERROR: Type '${t}' not supported`);
      }));
    }
    async first(colName) {
      const results = toArrayOfObjects(firstIfArray(await send(this.statement, this.params, 'ROWS_AND_COLUMNS'))).results;
      if (results.length === 0) return null;
      return colName === undefined ? results[0] : results[0][colName];
    }
    async all() {
      return toArrayOfObjects(firstIfArray(await send(this.statement, this.params, 'ROWS_AND_COLUMNS')));
    }
    async run() {
      return firstIfArray(await send(this.statement, this.params, 'NONE'));
    }
    async raw(options) {
      const response = firstIfArray(await send(this.statement, this.params, 'ROWS_AND_COLUMNS'));
      if (!('results' in response)) return [];
      const { rows, columns } = response.results;
      return options?.columnNames ? [columns, ...rows] : rows;
    }
  }
  return {
    prepare: (sql) => new Statement(sql),
    batch: async (statements) => (await send(statements.map((s) => s.statement), statements.map((s) => s.params), 'ROWS_AND_COLUMNS')).map(toArrayOfObjects),
  };
}

// ---------------------------------------------------------------------------
// KV の shim。本番の KV は Worker の外にあるので、値の出し入れは差し引く。type: 'json' の JSON.parse は Worker の側に数える

function kvStore(entries = []) {
  const map = new Map(entries);
  return {
    entries: () => [...map],
    async get(key, options) {
      const type = typeof options === 'string' ? options : options?.type ?? 'text';
      const value = outside(() => map.get(key) ?? null);
      await null;
      if (value === null) return null;
      return type === 'json' ? JSON.parse(value) : value;
    },
    async put(key, value) {
      outside(() => map.set(key, String(value)));
      await null;
    },
    async delete(key) {
      outside(() => map.delete(key));
      await null;
    },
    async list({ prefix = '', limit = 1000 } = {}) {
      const keys = outside(() => [...map.keys()].filter((k) => k.startsWith(prefix)).sort().slice(0, limit).map((name) => ({ name })));
      await null;
      return { keys, list_complete: true, cacheStatus: null };
    },
  };
}

const benchEnv = (db, kv) => ({
  DB: d1Client(d1Server(db)), OAUTH_KV: kv, WORKER_JWT_SECRET: SECRET, ADMIN_USER_ID: 'admin-user',
  GOOGLE_CLIENT_ID, OPENAI_API_KEY: 'sk-bench', PUBLIC_ORIGIN,
});

const base64url = (bytes) => Buffer.from(bytes).toString('base64url');

/**
 * AI 接続のアクセストークンを1つ作り、そのときの KV の中身ごと残す。
 * 測るプロセスはこれを読み込み、OAuthProvider が温まっていない状態から /mcp を呼ぶ。手順は src/test/oauthClient.ts と同じ
 */
async function setupOAuth() {
  const db = new DatabaseSync(paths.db);
  const kv = kvStore();
  const env = benchEnv(db, kv);
  const app = (await import(pathToFileURL(paths.bundle).href)).default;
  const call = (path, init) => app.fetch(new Request(`${PUBLIC_ORIGIN}${path}`, init), env, { waitUntil() {}, passThroughOnException() {} });
  const ok = async (res, status) => {
    if (res.status !== status) throw new Error(`oauth setup: ${res.status} ${await res.text()}`);
    return res;
  };
  const redirectUri = 'https://client.example/callback';
  const registered = await ok(await call('/oauth/register', {
    method: 'POST', headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ client_name: 'Bench', redirect_uris: [redirectUri], token_endpoint_auth_method: 'none',
      grant_types: ['authorization_code', 'refresh_token'], response_types: ['code'] }),
  }), 201);
  const clientId = (await registered.json()).client_id;
  const verifier = base64url(randomBytes(32));
  const challenge = base64url(createHash('sha256').update(verifier).digest());
  const resource = `${PUBLIC_ORIGIN}/mcp`;
  const consent = await ok(await call(`/authorize?${new URLSearchParams({
    response_type: 'code', client_id: clientId, redirect_uri: redirectUri, code_challenge: challenge,
    code_challenge_method: 'S256', state: 's', resource, scope: 'bitelog:read bitelog:write' })}`), 200);
  const html = await consent.text();
  const handle = /name="handle" value="([^"]+)"/.exec(html)[1];
  const cookie = consent.headers.getSetCookie().map((c) => c.split(';')[0]).join('; ');
  const approved = await ok(await call('/authorize', {
    method: 'POST', headers: { Cookie: cookie, 'Content-Type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({ handle, session: sessionJwt(ME), access: 'write' }),
  }), 302);
  const code = new URL(approved.headers.get('Location')).searchParams.get('code');
  const token = await ok(await call('/oauth/token', {
    method: 'POST', headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({ grant_type: 'authorization_code', code, redirect_uri: redirectUri, client_id: clientId,
      code_verifier: verifier, resource }),
  }), 200);
  writeFileSync(join(paths.fixtures, 'oauth.json'), JSON.stringify({ token: (await token.json()).access_token, kv: kv.entries() }));
  db.close();
}

// ---------------------------------------------------------------------------
// fetch の差し替え。相手の側（応答を作る処理）は差し引く。送る本文をバイト列にする処理は Worker の側として数える

function installFetch(keys) {
  const fixtures = {
    photo: readFileSync(join(paths.fixtures, 'openai-photo.json')),
    named: readFileSync(join(paths.fixtures, 'openai-named.json')),
  };
  globalThis.fetch = async (input, init) => {
    if (typeof init?.body === 'string') encoder.encode(init.body);
    const url = String(input);
    const res = outside(() => {
      const json = (bytes) => new Response(bytes, { headers: { 'content-type': 'application/json' } });
      if (url === 'https://api.openai.com/v1/responses') return json(init.body.includes('web_search') ? fixtures.named : fixtures.photo);
      if (url === 'https://www.googleapis.com/oauth2/v3/certs') return json(JSON.stringify({ keys: keys.google }));
      if (url === 'https://appleid.apple.com/auth/keys') return json(JSON.stringify({ keys: keys.apple }));
      throw new Error(`bench: 想定していない fetch ${url}`);
    });
    await null;
    return res;
  };
}

/** Google/Apple の鍵の一覧と、そのうち1つで署名した ID トークン。node:crypto で作る */
function identityKeys() {
  const make = (kid) => {
    const { publicKey, privateKey } = generateKeyPairSync('rsa', { modulusLength: 2048 });
    return { kid, privateKey, jwk: { ...publicKey.export({ format: 'jwk' }), kid, alg: 'RS256', use: 'sig' } };
  };
  const google = [make('g1'), make('g2')];
  const apple = [make('a1'), make('a2'), make('a3')];
  const sign = (key, payload) => {
    const head = b64url(JSON.stringify({ alg: 'RS256', kid: key.kid, typ: 'JWT' }));
    const body = b64url(JSON.stringify(payload));
    const sig = createSign('RSA-SHA256').update(`${head}.${body}`).sign(key.privateKey, 'base64url');
    return `${head}.${body}.${sig}`;
  };
  const exp = Math.floor(Date.now() / 1000) + 3600;
  return {
    keys: { google: google.map((k) => k.jwk), apple: apple.map((k) => k.jwk) },
    googleToken: sign(google[1], { iss: 'https://accounts.google.com', aud: GOOGLE_CLIENT_ID, sub: 'g-sub', exp }),
    appleToken: sign(apple[2], { iss: 'https://appleid.apple.com', aud: 'com.watahiki.BiteLog', sub: 'a-sub', exp }),
  };
}

// ---------------------------------------------------------------------------
// シナリオ。req は呼ぶたびに新しい Request を作る（本文は1回しか読めない）。i は何回目か

const H = 'http://bench.local';
const get = (path, user = ME) => () => new Request(H + path, { headers: { Authorization: `Bearer ${sessionJwt(user)}` } });
const post = (path, body, type, user = ME) => new Request(H + path, {
  method: 'POST', body, headers: { Authorization: `Bearer ${sessionJwt(user)}`, 'Content-Type': type },
});
const fixture = (name) => readFileSync(join(paths.fixtures, name), 'utf8');
const items = (j) => `items=${j.items?.length}`;

const mcp = (message) => () => {
  const { token } = JSON.parse(fixture('oauth.json'));
  return () => new Request(`${PUBLIC_ORIGIN}/mcp`, {
    method: 'POST', body: JSON.stringify({ jsonrpc: '2.0', id: 1, ...message }),
    headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json', 'MCP-Protocol-Version': '2025-11-25' },
  });
};
const mcpTool = (name, args) => ({
  req: mcp({ method: 'tools/call', params: { name, arguments: args } }),
  check: (j) => `error=${!!(j.error || j.result?.isError)}`,
});

const SCENARIOS = {
  'health': { req: () => () => new Request(`${H}/health`), check: (j) => `ok=${j.ok}` },
  'oauth-metadata': { req: () => () => new Request(`${PUBLIC_ORIGIN}/.well-known/oauth-authorization-server`), check: (j) => `issuer=${!!j.issuer}` },
  'mcp-initialize': { req: mcp({ method: 'initialize', params: { protocolVersion: '2025-11-25' } }), check: (j) => `version=${j.result?.protocolVersion}` },
  'mcp-tools-list': { req: mcp({ method: 'tools/list' }), check: (j) => `tools=${j.result?.tools?.length}` },
  'mcp-get-day': mcpTool('get_day', { date: '2026-12-01' }),
  'mcp-search-foods': mcpTool('search_foods', { query: '卵' }),
  'mcp-get-stats': mcpTool('get_stats', { from: '2026-11-10', to: '2026-12-09' }),
  'auth-verify': { req: () => get('/api/auth/verify'), check: (j) => `user=${j.userId}` },
  'auth-refresh': { req: () => () => post('/api/auth/refresh', '', 'text/plain'), check: (j) => `token=${!!j.token}` },
  'signin-google': {
    req: (id) => () => new Request(`${H}/api/auth/signin`, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ provider: 'google', identityToken: id.googleToken }) }),
    check: (j) => `user=${j.userId}`,
  },
  'signin-apple': {
    req: (id) => () => new Request(`${H}/api/auth/signin`, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ provider: 'apple', identityToken: id.appleToken }) }),
    check: (j) => `user=${j.userId}`,
  },
  'fm-list-20': { req: () => get('/api/food-masters?limit=20&offset=0'), check: items },
  'fm-list-500': { req: () => get('/api/food-masters?limit=500&offset=0'), check: items },
  'fm-mine-20': { req: () => get('/api/food-masters?limit=20&offset=0&onlyMine=true'), check: items },
  'fm-q-egg-20': { req: () => get(`/api/food-masters?q=${encodeURIComponent('卵')}&limit=20&offset=0`), check: (j) => `${items(j)} total=${j.total}` },
  'fm-q-rice-20': { req: () => get(`/api/food-masters?q=${encodeURIComponent('ご飯')}&limit=20&offset=0`), check: (j) => `${items(j)} total=${j.total}` },
  'fm-q-no-50': { req: () => get(`/api/food-masters?q=${encodeURIComponent('の')}&limit=50&offset=0`), check: (j) => `${items(j)} total=${j.total}` },
  'log-day': { req: () => get('/api/log-items?logDate=2026-12-01'), check: items },
  'log-page-500': { req: () => get('/api/log-items'), check: items },
  // iOS の統計の画面は、見える期間の3倍を先に読む。週 21日、月 90日、年 1095日
  'log-summary-21d': { req: () => get('/api/log-items/summary?from=2026-11-19&to=2026-12-09'), check: items },
  'log-summary-31d': { req: () => get('/api/log-items/summary?from=2026-11-09&to=2026-12-09'), check: items },
  'log-summary-90d': { req: () => get('/api/log-items/summary?from=2026-09-11&to=2026-12-09'), check: items },
  'log-summary-365d': { req: () => get('/api/log-items/summary?from=2025-12-10&to=2026-12-09'), check: items },
  'log-summary-3y': { req: () => get('/api/log-items/summary?from=2023-12-11&to=2026-12-09'), check: items },
  'body-range-90d': { req: () => get('/api/body-measurements?from=2026-09-11&to=2026-12-09&limit=5000'), check: items },
  'body-range-180d': { req: () => get('/api/body-measurements?from=2026-06-13&to=2026-12-09&limit=5000'), check: items },
  'body-range-3y': { req: () => get('/api/body-measurements?from=2023-12-11&to=2026-12-09&limit=5000'), check: items },
  'stats-7d': { req: () => get('/api/statistics/daily?from=2026-12-03&to=2026-12-09'), check: items },
  'stats-30d': { req: () => get('/api/statistics/daily?from=2026-11-10&to=2026-12-09'), check: items },
  'stats-60d': { req: () => get('/api/statistics/daily?from=2026-10-11&to=2026-12-09'), check: items },
  'stats-90d': { req: () => get('/api/statistics/daily?from=2026-09-11&to=2026-12-09'), check: items },
  'stats-365d': { req: () => get('/api/statistics/daily?from=2025-12-10&to=2026-12-09'), check: items },
  'stats-all-3y': { req: () => get('/api/statistics/daily?from=2023-12-10&to=2026-12-09'), check: items },
  'body-list-1000': { req: () => get('/api/body-measurements'), check: items },
  'body-list-5000': { req: () => get('/api/body-measurements?limit=5000'), check: items },
  ...Object.fromEntries([200, 400].map((n) => [`body-import-${n}`, {
    warm: 20, write: true,
    req: () => { const csv = fixture(`body-${n}.csv`); return (i) => post('/api/body-measurements/import', csv, 'text/csv', `import-${i}`); },
    check: (j) => `created=${j.created} skipped=${j.skipped}`,
  }])),
  'body-import-5000': {
    warm: 15, write: true,
    req: () => { const csv = fixture('body-5000.csv'); return (i) => post('/api/body-measurements/import', csv, 'text/csv', `import-${i}`); },
    check: (j) => `created=${j.created} skipped=${j.skipped}`,
  },
  ...Object.fromEntries([[50, 20], [100, 20], [200, 20], [1000, 20], [3000, 10], [10000, 5]].map(([n, warm]) => [`csv-import-${n}`, {
    warm, write: true,
    req: () => { const csv = fixture(`log-${n}.csv`); return (i) => post('/api/csv/import', csv, 'text/csv', `import-${i}`); },
    check: (j) => `created=${j.created} skipped=${j.skipped} fm=${j.foodMastersCreated}`,
  }])),
  ...Object.fromEntries([['100k', ''], ['500k', ''], ['2m', ''], ['500k', 'named']].map(([size, named]) => [`ai-${named || 'photo'}-${size}`, {
    req: () => {
      const body = JSON.stringify({ imageBase64: fixture(`image-${size}.b64`), note: '半分残した', ...(named ? { menuName: '店 親子丼' } : {}) });
      return () => post('/api/ai/analyze-food', body, 'application/json');
    },
    check: (j) => `kcal=${j.calories} components=${j.components?.length}`,
  }])),
};

// ---------------------------------------------------------------------------
// child: 1つのシナリオを新しいプロセスで測る

/** Node が後から読み込む内部の JS を先に動かしておく。workerd ではこれらは C++ で最初から入っている */
async function prewarmRuntime() {
  await new Request('http://x/', { method: 'POST', body: 'a', headers: { a: 'b' } }).text();
  await new Response('{"a":1}', { headers: { 'content-type': 'application/json' } }).json();
  new Headers({ a: 'b' }).get('a');
  new URL('http://x/?a=1').searchParams.get('a');
  new URLSearchParams('a=1').toString();
  decoder.decode(encoder.encode('あ'));
  atob(btoa('a'));
  crypto.randomUUID();
  const hmac = await crypto.subtle.importKey('raw', encoder.encode('k'), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign', 'verify']);
  const mac = await crypto.subtle.sign('HMAC', hmac, encoder.encode('x'));
  await crypto.subtle.verify('HMAC', hmac, mac, encoder.encode('x'));
  const { publicKey, privateKey } = generateKeyPairSync('rsa', { modulusLength: 2048 });
  const rsa = await crypto.subtle.importKey('jwk', publicKey.export({ format: 'jwk' }), { name: 'RSASSA-PKCS1-v1_5', hash: 'SHA-256' }, false, ['verify']);
  const sig = createSign('RSA-SHA256').update('x').sign(privateKey);
  await crypto.subtle.verify('RSASSA-PKCS1-v1_5', rsa, sig, encoder.encode('x'));
}

async function child(name) {
  const scenario = SCENARIOS[name];
  if (!scenario) throw new Error(`知らないシナリオ ${name}`);
  const warmN = Number(args.warm ?? scenario.warm ?? 50);

  // DB はシナリオごとに複製して使う（APFS では複製は一瞬）。書き込むシナリオがほかに響かないように
  mkdirSync(paths.tmp, { recursive: true });
  const dbPath = join(paths.tmp, `${nodeProcess.pid}.sqlite`);
  copyFileSync(paths.db, dbPath, constants.COPYFILE_FICLONE);
  const db = new DatabaseSync(dbPath);
  const id = identityKeys();
  installFetch(id.keys);
  const env = benchEnv(db, kvStore(JSON.parse(fixture('oauth.json')).kv));
  const ctx = { waitUntil() {}, passThroughOnException() {} };
  const makeReq = scenario.req(id);

  if (!args['no-prewarm']) await prewarmRuntime();
  await import(pathToFileURL(paths.empty).href); // ESM の読み込みの仕組みを先に動かしておく

  const m0 = cpu();
  const app = (await import(pathToFileURL(paths.bundle).href)).default;
  const moduleMs = (cpu() - m0) / 1000;

  // 同じスレッドの inspector は post の応答をその場で返す
  const session = args['profile-out'] ? new Session() : null;
  const post = (method, params) => {
    let out;
    session.post(method, params, (err, res) => { if (err) throw err; out = res; });
    return out;
  };
  if (session) {
    session.connect();
    post('Profiler.enable');
    post('Profiler.setSamplingInterval', { interval: 50 });
  }
  const profiles = [];

  const errors = [];
  let lastCheck = '';
  const once = async (i) => {
    const req = makeReq(i);
    if (session) post('Profiler.start');
    excludedUs = 0;
    const t0 = cpu();
    const res = await app.fetch(req, env, ctx);
    const ms = (cpu() - t0 - excludedUs) / 1000;
    if (session) profiles.push({ i, profile: post('Profiler.stop').profile });
    const excludedMs = excludedUs / 1000;
    const text = await res.text();
    if (res.status >= 300) errors.push(`${res.status} ${text.slice(0, 200)}`);
    else lastCheck = scenario.check(JSON.parse(text));
    return { ms, excludedMs };
  };

  const cold = await once(0);
  const coldCheck = lastCheck;
  const warm = [];
  for (let i = 1; i <= warmN; i++) warm.push(await once(i));

  // Node で本文を読むだけの CPU。workerd では C++ なので、大きな本文のルートではこのぶん多めに出ている
  const read = [];
  for (let i = 0; i < 5; i++) {
    const r = makeReq(10_000 + i);
    const t = cpu();
    await r.arrayBuffer();
    read.push((cpu() - t) / 1000);
  }

  db.close();
  rmSync(dbPath, { force: true });
  if (session) writeFileSync(args['profile-out'], JSON.stringify(profiles));
  nodeProcess.stdout.write(JSON.stringify({
    name, moduleMs, cold: cold.ms, coldExcluded: cold.excludedMs, coldCheck, check: lastCheck,
    warm: warm.map((w) => w.ms), warmExcludedMedian: median(warm.map((w) => w.excludedMs)),
    bodyReadMs: median(read), errors,
  }) + '\n');
}

// ---------------------------------------------------------------------------
// run: シナリオを新しいプロセスで reps 回ずつ。シナリオの順を毎回回して、時間による揺れを偏らせない

function run() {
  if (!existsSync(paths.bundle)) throw new Error('先に setup を流す');
  const names = Object.keys(SCENARIOS).filter((n) => !args.only || n.includes(args.only));
  const reps = Number(args.reps);
  const samples = Object.fromEntries(names.map((n) => [n, []]));
  for (let r = 0; r < reps; r++) {
    for (const name of names) {
      const extra = [...(args.warm ? ['--warm', args.warm] : []), ...(args['no-prewarm'] ? ['--no-prewarm'] : []),
        '--control-spin', args['control-spin']];
      const p = spawnSync(nodeProcess.execPath, [SELF, 'child', name, '--work', WORK, ...extra], { encoding: 'utf8', maxBuffer: 64 << 20 });
      if (p.status !== 0) throw new Error(`${name}: ${p.stderr}`);
      samples[name].push(JSON.parse(p.stdout.trim().split('\n').at(-1)));
      nodeProcess.stderr.write('.');
    }
  }
  nodeProcess.stderr.write('\n');

  const f = (x) => x.toFixed(2);
  const rows = names.map((name) => {
    const s = samples[name];
    const colds = s.map((x) => x.cold);
    const warmMedians = s.map((x) => median(x.warm));
    const allWarm = s.flatMap((x) => x.warm);
    return {
      name,
      coldMedian: median(colds), coldMin: Math.min(...colds), coldMax: Math.max(...colds),
      warmMedian: median(warmMedians), warmMin: Math.min(...warmMedians), warmMax: Math.max(...warmMedians),
      warmP90: quantile(allWarm, 0.9), warmN: allWarm.length,
      excludedColdMedian: median(s.map((x) => x.coldExcluded)), excludedWarmMedian: median(s.map((x) => x.warmExcludedMedian)),
      bodyReadMs: median(s.map((x) => x.bodyReadMs)),
      moduleMs: median(s.map((x) => x.moduleMs)),
      errors: s.flatMap((x) => x.errors).length, firstError: s.flatMap((x) => x.errors)[0],
      check: `${s[0].coldCheck} / ${s[0].check}`,
    };
  });
  const moduleAll = names.flatMap((n) => samples[n].map((x) => x.moduleMs));
  const lines = [
    `module eval: median ${f(median(moduleAll))} ms (min ${f(Math.min(...moduleAll))}, max ${f(Math.max(...moduleAll))}, n=${moduleAll.length})`,
    '',
    '| scenario | cold median (min-max) | warm median (min-max of per-process medians) | warm p90 | sqlite excluded cold/warm | body read in Node | errors | check (cold / last) |',
    '|---|---|---|---|---|---|---|---|',
    ...rows.map((r) => `| ${r.name} | ${f(r.coldMedian)} (${f(r.coldMin)}-${f(r.coldMax)}) | ${f(r.warmMedian)} (${f(r.warmMin)}-${f(r.warmMax)}) | ${f(r.warmP90)} | ${f(r.excludedColdMedian)}/${f(r.excludedWarmMedian)} | ${f(r.bodyReadMs)} | ${r.errors}${r.firstError ? ` ${r.firstError.slice(0, 60)}` : ''} | ${r.check} |`),
  ];
  console.log(lines.join('\n'));
  // 絞り込みや条件ごとに別のファイルにする。全部の結果を一部だけの結果で上書きしないように
  const tag = [args.only && `only-${args.only}`, args['no-prewarm'] && 'no-prewarm', args['control-spin'] !== '0' && `spin-${args['control-spin']}`]
    .filter(Boolean).join('-') || 'all';
  writeFileSync(join(WORK, `results-${tag}.json`), JSON.stringify({ at: new Date().toISOString(), node: nodeProcess.version, reps, args, rows, samples }, null, 1));
  writeFileSync(join(WORK, `results-${tag}.md`), lines.join('\n') + '\n');
}

// ---------------------------------------------------------------------------
// profile: 測る区間だけのプロファイルを1回ごとに取り、自分の時間を関数ごとに足す。コールド（1回目）と温まったあとを分けて出す。
// 差し引いている D1 の側（outside の下）は数えない。バンドルの行は、その前にある esbuild の「// src/...」の注釈で元のファイルに戻す

function profile(name) {
  if (!name) throw new Error('profile <シナリオ名>');
  mkdirSync(join(WORK, 'prof'), { recursive: true });
  const out = join(WORK, 'prof', `${name}-${Date.now()}.json`);
  const p = spawnSync(nodeProcess.execPath, [SELF, 'child', name, '--work', WORK, '--warm', args.warm ?? '50', '--profile-out', out],
    { encoding: 'utf8', maxBuffer: 64 << 20 });
  if (p.status !== 0) throw new Error(p.stderr);
  const profiles = JSON.parse(readFileSync(out, 'utf8'));

  const sourceOf = [];
  let current = '(bundle)';
  for (const line of readFileSync(paths.bundle, 'utf8').split('\n')) {
    const m = /^\/\/ ((?:\.\.\/)*(?:src|node_modules)\/\S+)/.exec(line);
    if (m) current = m[1].replace(/^.*node_modules\/(?:\.bun\/[^/]+\/node_modules\/)?/, '');
    sourceOf.push(current);
  }
  const keyOf = ({ functionName, url, lineNumber }) => {
    if (url.endsWith(`/bundle/${BUNDLE_NAME}`)) return `${functionName || '(anonymous)'} @ ${sourceOf[lineNumber] ?? '?'}:${lineNumber + 1}`;
    if (url.endsWith('cpu.mjs')) return `${functionName || '(anonymous)'} @ harness`;
    return `${functionName || '(anonymous)'} @ ${url || '(native)'}`;
  };
  const summarize = (list) => {
    const self = new Map();
    let total = 0;
    for (const { profile: prof } of list) {
      const dt = new Map();
      prof.samples.forEach((id, i) => dt.set(id, (dt.get(id) ?? 0) + (prof.timeDeltas[i] ?? 0)));
      const byId = new Map(prof.nodes.map((n) => [n.id, n]));
      const walk = (id) => {
        const node = byId.get(id);
        if (node.callFrame.functionName === 'outside') return;
        // プロファイラを止める呼び出しそのもの。測っている処理ではない
        if (node.callFrame.url === 'node:inspector') return;
        if (!['(idle)', '(program)', '(root)'].includes(node.callFrame.functionName)) {
          const t = dt.get(id) ?? 0;
          const key = keyOf(node.callFrame);
          self.set(key, (self.get(key) ?? 0) + t);
          total += t;
        }
        for (const c of node.children ?? []) walk(c);
      };
      walk(prof.nodes[0].id);
    }
    return { total, top: [...self].sort((a, b) => b[1] - a[1]).slice(0, 20) };
  };
  const print = (label, list) => {
    const { total, top } = summarize(list);
    console.log(`${label}: ${(total / 1000 / list.length).toFixed(2)} ms per call sampled (${list.length} calls)`);
    for (const [k, t] of top) console.log(`${(t / 1000 / list.length).toFixed(3).padStart(8)} ms  ${(100 * t / total).toFixed(1).padStart(5)}%  ${k}`);
  };
  console.log(`profile ${name} -> ${out}`);
  print('cold (1st call)', profiles.filter((x) => x.i === 0));
  if (profiles.length > 1) print('warm', profiles.filter((x) => x.i > 0));
}

const [command, name] = positionals;
if (command === 'setup') {
  setup();
  await setupOAuth();
}
else if (command === 'run') run();
else if (command === 'child') await child(name);
else if (command === 'profile') profile(name);
else throw new Error('setup | run | profile <シナリオ名>');
