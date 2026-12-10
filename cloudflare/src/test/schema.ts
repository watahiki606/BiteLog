// テストの D1 に、本番と同じ schema.sql で表を作る。
// 各テストが表の作成文を手で写すと、列を足したときに写し漏れて本番と食い違う。
import schema from '../../schema.sql?raw';

/**
 * 文を ; で分けて順に流す。行の頭の -- から行末までは注釈として外す。
 * トリガーは本体の中にも ; があるので、END までを1つの文にする
 */
export async function applySql(db: D1Database, sql: string): Promise<void> {
  const statements: string[] = [];
  let pending = '';
  for (const part of sql.replace(/^\s*--.*$/gm, '').split(';')) {
    pending += part;
    if (/\bCREATE\s+TRIGGER\b/i.test(pending) && !/\bEND\s*$/i.test(pending)) {
      pending += ';';
      continue;
    }
    if (pending.trim()) statements.push(pending.trim());
    pending = '';
  }
  await db.batch(statements.map((s) => db.prepare(s)));
}

export async function applySchema(db: D1Database): Promise<void> {
  await applySql(db, schema);
}
