// 計測用の Worker。本番の app をそのまま動かし、1リクエストで D1 が読んだ行数を x-rows-read で返す。
// 無料プランの上限は読み取り行数で決まるので、SQL を手で写して測るのではなく、ルートを通した値を測る
import app from '../src/index';
import type { Bindings } from '../src/types';
import { countingDatabase } from '../src/test/countingDb';

export default {
  async fetch(request: Request, env: Bindings, ctx: ExecutionContext): Promise<Response> {
    // 送った SQL をそのまま流し、結果と meta を返す。1つのクエリが何行読むかを見るため
    if (new URL(request.url).pathname === '/__bench/sql') {
      const result = await env.DB.prepare(await request.text()).all();
      return Response.json({ results: result.results, meta: result.meta });
    }
    const { db, usage } = countingDatabase(env.DB);
    const response = await app.fetch(request, { ...env, DB: db }, ctx);
    const counted = new Response(response.body, response);
    counted.headers.set('x-rows-read', String(usage.rowsRead));
    counted.headers.set('x-queries', String(usage.queries));
    return counted;
  },
};
