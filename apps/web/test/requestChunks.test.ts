import { describe, expect, it } from 'bun:test';
import { csvParts, dateRanges } from '../src/lib/requestChunks';

describe('dateRanges', () => {
  it('両端を含めて決まった日数ずつに分かれ、最後の片は残りの日数になる', () => {
    expect(dateRanges('2026-01-01', '2026-03-05', 31)).toEqual([
      { from: '2026-01-01', to: '2026-01-31' },
      { from: '2026-02-01', to: '2026-03-03' },
      { from: '2026-03-04', to: '2026-03-05' },
    ]);
  });

  it('年をまたいでも、日を飛ばさず重ねずにつながる', () => {
    const ranges = dateRanges('2023-12-11', '2026-12-09', 60);
    const day = (s: string) => Date.parse(`${s}T00:00:00Z`) / 86_400_000;
    expect(ranges.reduce((sum, r) => sum + day(r.to) - day(r.from) + 1, 0)).toBe(1095);
    for (let i = 1; i < ranges.length; i++) expect(day(ranges[i].from) - day(ranges[i - 1].to)).toBe(1);
  });

  it('1日だけの期間はそのまま1つになる', () => {
    expect(dateRanges('2026-12-09', '2026-12-09', 31)).toEqual([{ from: '2026-12-09', to: '2026-12-09' }]);
  });
});

describe('csvParts', () => {
  it('見出しを付けて決まった行数ずつに分かれ、空の行は捨てる', () => {
    const csv = 'measuredAt,weightKg\r\n2026-01-01T00:00:00Z,50\n\n2026-01-02T00:00:00Z,51\n  \n2026-01-03T00:00:00Z,52\n';
    expect(csvParts(csv, 2)).toEqual([
      'measuredAt,weightKg\n2026-01-01T00:00:00Z,50\n2026-01-02T00:00:00Z,51',
      'measuredAt,weightKg\n2026-01-03T00:00:00Z,52',
    ]);
  });

  it('データの行が無い CSV はそのまま送り、サーバーに断らせる', () => {
    expect(csvParts('measuredAt\n', 200)).toEqual(['measuredAt\n']);
  });
});
