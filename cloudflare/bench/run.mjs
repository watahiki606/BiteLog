// 食品マスタの一覧と検索が D1 から読む行数を、手元の D1 で測る。
//
//   node bench/run.mjs --data <食品マスタの JSONL> --schema <schema.sql> --out <結果.json> [--migration <sql>]
//
// --data は food_masters の行を1行1件の JSON で並べたもの。作った人の id は仮の名前に置き換えて入れる。
// --keep を渡すと、測ったあとの D1 をそのフォルダに残す。
// --migration を渡すと、--schema で表を作って食品を入れたあとに流す。本番に流すのと同じ順で測るため。
// 結果には、リクエストごとの読んだ行数と応答の本文を書く。前後の本文が同じなら、結果と並び順は変わっていない
import { spawn, spawnSync } from 'node:child_process';
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { parseArgs } from 'node:util';
import { SignJWT } from 'jose';

const { values: args } = parseArgs({
  options: {
    data: { type: 'string' }, schema: { type: 'string' }, out: { type: 'string' }, migration: { type: 'string' },
    // 渡すと、測ったあとの D1 をこのフォルダに残す。クエリプランを見るときに使う
    keep: { type: 'string' },
  },
});
if (!args.data || !args.schema || !args.out) throw new Error('--data, --schema, --out が要る');

const CONFIG = new URL('./wrangler.toml', import.meta.url).pathname;
const PORT = 8799;
const ME = 'user-1';

const quote = (v) => (v === null ? 'NULL' : typeof v === 'number' ? String(v) : `'${String(v).replaceAll("'", "''")}'`);

/** 作った人の id を、食品の多い順に shared-0, user-1, user-2 … へ置き換える。国の一覧はそのまま */
function pseudonymize(rows) {
  const counts = new Map();
  for (const r of rows) if (r.created_by !== 'composition') counts.set(r.created_by, (counts.get(r.created_by) ?? 0) + 1);
  const names = new Map([...counts].sort((a, b) => b[1] - a[1]).map(([id], i) => [id, i === 0 ? 'shared-0' : `user-${i}`]));
  return rows.map((r) => ({ ...r, created_by: names.get(r.created_by) ?? r.created_by }));
}

/** 毎回同じ並びになる乱数 */
function random(seed) {
  let s = seed;
  return () => ((s = (s * 1103515245 + 12345) % 2147483648) / 2147483648);
}

/** ME がよく使う食品。回数 0 で最後に使った日だけ残る行と、回数が同じ行も混ぜる */
function usageRows(rows) {
  const next = random(42);
  const picked = new Set();
  while (picked.size < 300) picked.add(rows[Math.floor(next() * rows.length)].id);
  return [...picked].map((id, i) => ({
    user_id: ME,
    food_master_id: id,
    usage_count: i % 10 === 0 ? 0 : 1 + Math.floor(next() * 20),
    last_used_date: `2026-${String(1 + Math.floor(next() * 12)).padStart(2, '0')}-${String(1 + Math.floor(next() * 28)).padStart(2, '0')} 08:00:00`,
    last_number_of_servings: 1,
  }));
}

function insertSql(table, rows) {
  const columns = Object.keys(rows[0]);
  return rows.map((r) => `INSERT INTO ${table} (${columns.join(', ')}) VALUES (${columns.map((c) => quote(r[c])).join(', ')});`).join('\n');
}

function d1(state, file) {
  const r = spawnSync('npx', ['wrangler', 'd1', 'execute', 'bitelog-bench', '--local', '--config', CONFIG,
    '--persist-to', state, '--file', file, '--yes'], { encoding: 'utf8' });
  if (r.status !== 0) throw new Error(`d1 execute ${file}: ${r.stderr}${r.stdout}`);
}

const SEARCH_WORDS = [
  '卵', '肉', 'の', 'a', 'ご飯', 'ごはん', '鶏むね肉', '鶏肉', '豚', 'にわとり', 'サーモン', '牛乳', 'ヨーグルト',
  'プロテイン', 'PROTEIN', 'protein', 'chicken', '納豆', '豆腐', 'パン', 'チキン', 'サラダ', 'バナナ', 'コーヒー',
  'ラーメン', 'おにぎり', '味噌汁', 'カレーライス', 'から揚げ', 'ハンバーグ', '鶏 むね', 'サラダ チキン', 'zzzz',
];

function requests() {
  const list = [];
  for (const [limit, offset] of [[20, 0], [20, 20], [20, 200], [30, 0], [30, 3000], [50, 0], [500, 0]]) {
    list.push({ q: '', limit, offset });
  }
  list.push({ q: '', limit: 20, offset: 0, onlyMine: true }, { q: '', limit: 20, offset: 20, onlyMine: true });
  for (const q of SEARCH_WORDS) {
    list.push({ q, limit: 20, offset: 0 }, { q, limit: 20, offset: 20 }, { q, limit: 50, offset: 0 },
      { q, limit: 20, offset: 0, onlyMine: true });
  }
  list.push({ q: '卵', limit: 20, offset: 100000 });
  return list;
}

async function waitForWorker() {
  for (let i = 0; i < 120; i++) {
    try {
      if ((await fetch(`http://127.0.0.1:${PORT}/health`)).ok) return;
    } catch { /* 起動待ち */ }
    await new Promise((r) => setTimeout(r, 500));
  }
  throw new Error('wrangler dev が立ち上がらない');
}

const state = args.keep ?? mkdtempSync(join(tmpdir(), 'bitelog-bench-'));
mkdirSync(state, { recursive: true });
try {
  const foods = pseudonymize(readFileSync(args.data, 'utf8').trim().split('\n').map((l) => JSON.parse(l)));
  const loadFile = join(state, 'load.sql');
  writeFileSync(loadFile, [readFileSync(args.schema, 'utf8'), insertSql('food_masters', foods),
    insertSql('user_food_stats', usageRows(foods))].join('\n'));
  d1(state, loadFile);
  if (args.migration) d1(state, args.migration);

  const dev = spawn('npx', ['wrangler', 'dev', '--config', CONFIG, '--persist-to', state, '--port', String(PORT)],
    { stdio: 'ignore' });
  try {
    await waitForWorker();
    const token = await new SignJWT({ sub: ME }).setProtectedHeader({ alg: 'HS256' }).setExpirationTime('1h')
      .sign(new TextEncoder().encode('bench-secret'));
    const results = [];
    for (const r of requests()) {
      const params = new URLSearchParams({ q: r.q, limit: String(r.limit), offset: String(r.offset), ...(r.onlyMine ? { onlyMine: 'true' } : {}) });
      const res = await fetch(`http://127.0.0.1:${PORT}/api/food-masters?${params}`, { headers: { Authorization: `Bearer ${token}` } });
      results.push({ ...r, status: res.status, rowsRead: Number(res.headers.get('x-rows-read')), body: await res.text() });
    }
    writeFileSync(args.out, JSON.stringify(results, null, 1));
    const total = results.reduce((s, r) => s + r.rowsRead, 0);
    console.log(`${results.length} requests, rows read ${total}`);
  } finally {
    dev.kill();
  }
} finally {
  if (!args.keep) rmSync(state, { recursive: true, force: true });
}
