// Worker の無料プランは、1回のリクエストの CPU 時間が10ms まで。サーバーの CPU 時間は返す行数や
// 受け取る行数にほぼ比例するので、長い期間や大きな CSV は分けて送る。1回あたりの量は、立ち上がった
// 直後の Worker でも10ms に収まる大きさを cloudflare/bench/cpu.mjs で測って決めた。

/** /log-items/summary は日付×食事ごとに1行。1日に最大5行 */
export const SUMMARY_DAYS = 31;
/** /statistics/daily は1日に1行 */
export const DAILY_STATS_DAYS = 60;
/** 体組成の CSV の行数 */
export const BODY_CSV_ROWS = 200;

const DAY_MS = 86_400_000;
const toUtc = (day: string) => Date.parse(`${day}T00:00:00Z`);
const fromUtc = (ms: number) => new Date(ms).toISOString().slice(0, 10);

/** "yyyy-MM-dd" の期間 [from, to] を、両端を含めて days 日ずつに分ける。古い順に並ぶ */
export function dateRanges(from: string, to: string, days: number): { from: string; to: string }[] {
  const start = toUtc(from);
  const end = toUtc(to);
  if (Number.isNaN(start) || Number.isNaN(end) || start > end) return [{ from, to }];
  const ranges: { from: string; to: string }[] = [];
  for (let s = start; s <= end; s += days * DAY_MS) {
    ranges.push({ from: fromUtc(s), to: fromUtc(Math.min(s + (days - 1) * DAY_MS, end)) });
  }
  return ranges;
}

/** 分けた期間を並行して取り、古い順につなぐ */
export async function fetchByRanges<T>(
  from: string,
  to: string,
  days: number,
  fetchRange: (from: string, to: string) => Promise<T[]>,
): Promise<T[]> {
  const parts = await Promise.all(dateRanges(from, to, days).map((r) => fetchRange(r.from, r.to)));
  return parts.flat();
}

/** CSV を、見出しの行を付けた rows 行ずつの CSV に分ける。サーバーと同じく改行で区切り、空の行は捨てる */
export function csvParts(text: string, rows: number): string[] {
  const lines = text.split(/\r?\n/).filter((l) => l.trim());
  if (lines.length < 2) return [text];
  const [header, ...data] = lines;
  const parts: string[] = [];
  for (let i = 0; i < data.length; i += rows) parts.push([header, ...data.slice(i, i + rows)].join('\n'));
  return parts;
}
