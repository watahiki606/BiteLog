/**
 * 件数の決まらない書き込みを、D1 の batch に分ける。
 * 無料プランでは1回の呼び出しで D1 に投げられるクエリが50回までで、batch は何文あっても1回と数える。
 * 決まった数で分けると件数に比例して batch が増え、大きな CSV で上限を超える。
 * そこで1つの段階を最大 maxBatches 回に収め、件数が多いときは1回の batch を大きくする。
 * 少ないときは100件ずつにして、1回の batch が小さすぎないようにする
 */
export function batchChunks<T>(items: readonly T[], maxBatches = 10): T[][] {
  const size = Math.max(100, Math.ceil(items.length / maxBatches));
  const chunks: T[][] = [];
  for (let i = 0; i < items.length; i += size) chunks.push(items.slice(i, i + size));
  return chunks;
}
