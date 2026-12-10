// D1 への呼び出しの回数と、読んだ行数を数える。
// 無料プランの上限は、1回の呼び出しで投げるクエリの数（batch は1回）と、1日に読む行数で決まる。
// テストと bench/ の計測で、ルートを通したときの値を同じ数え方で見る

export type D1Usage = { queries: number; rowsRead: number };

type Meta = { rows_read?: number };

class CountingStatement {
  constructor(readonly inner: D1PreparedStatement, private readonly add: (meta: Meta) => void) {}

  bind(...values: unknown[]): CountingStatement {
    return new CountingStatement(this.inner.bind(...values), this.add);
  }

  async all<T>() {
    const result = await this.inner.all<T>();
    this.add(result.meta);
    return result;
  }

  async run<T>() {
    const result = await this.inner.run<T>();
    this.add(result.meta);
    return result;
  }

  // first() は meta を返さないので、all() で読んで先頭を返す。読む行数は同じ
  async first<T>(column?: string) {
    const result = await this.inner.all<Record<string, unknown>>();
    this.add(result.meta);
    const row = result.results[0];
    if (row === undefined) return null;
    return (column === undefined ? row : row[column]) as T;
  }
}

/** db を包み、呼び出しを usage に数える。batch は何文あっても1回と数える */
export function countingDatabase(db: D1Database): { db: D1Database; usage: D1Usage } {
  const usage: D1Usage = { queries: 0, rowsRead: 0 };
  const add = (meta: Meta) => { usage.rowsRead += meta.rows_read ?? 0; };
  const counted = {
    prepare: (sql: string) => new CountingStatement(db.prepare(sql), (meta) => { usage.queries++; add(meta); }),
    batch: async (statements: CountingStatement[]) => {
      usage.queries++;
      const results = await db.batch(statements.map((s) => s.inner));
      for (const r of results) add(r.meta);
      return results;
    },
  };
  return { db: counted as unknown as D1Database, usage };
}
