import useSWR from 'swr';
import { createClient } from '@/lib/api';
import type { DailyStat } from '@/lib/correlation';
import { DAILY_STATS_DAYS, fetchByRanges } from '@/lib/requestChunks';

function fetchDaily(from: string, to: string): Promise<DailyStat[]> {
  return fetchByRanges(from, to, DAILY_STATS_DAYS, async (from, to) => {
    const res = await createClient().api.statistics.daily.$get({ query: { from, to } });
    if (!res.ok) throw new Error('statistics/daily');
    const data = await res.json();
    return data.items as DailyStat[];
  });
}

const fetchDailyStats = ([, from, to]: [string, string, string]) => fetchDaily(from, to);

/** 最初に記録か体組成のある日から to まで。それより前を区切って呼んでも何も返らない */
async function fetchDailyHistory([, to]: [string, string]): Promise<DailyStat[]> {
  const res = await createClient().api.statistics['first-day'].$get();
  if (!res.ok) throw new Error('statistics/first-day');
  const { firstDay } = await res.json();
  return firstDay ? fetchDaily(firstDay, to) : [];
}

/**
 * 表示レンジ [from, to] の日次サマリ（栄養合計＋体組成平均をサーバー側でマージ済み）を取得。
 * useSummary と同様、レンジを SWR キーにして ◀▶ のレンジ移動だけ再取得し、
 * bucket/metric 切替（同一レンジ）では再取得しない。
 */
export function useDailyStats(from: string, to: string, onError: () => void) {
  return useSWR<DailyStat[]>(['stats-daily', from, to], fetchDailyStats, {
    keepPreviousData: true,
    revalidateOnFocus: false,
    onError,
  });
}

/** 全期間の日次サマリ。関係の分析のように、表示レンジと無関係に全部を見るとき */
export function useDailyStatsHistory(to: string, onError: () => void) {
  return useSWR<DailyStat[]>(['stats-history', to], fetchDailyHistory, {
    revalidateOnFocus: false,
    onError,
  });
}
