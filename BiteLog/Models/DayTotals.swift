import Foundation

/// 日ごとの合計。合計のカードと週の帯のリングに出す。
///
/// どちらも日付をキーにして引く。表示中の日の記録から出した合計を、ほかの日のカードに
/// 出してしまわないようにするため。めくった直後に前の日の数字が残るのはこの取り違え。
enum DayTotals {
  /// 週の集計を日ごとにまとめる。`days` のうち記録の無い日は空の合計として持ち、
  /// まだ読んでいない日と区別する。
  static func summaries(_ rows: [DaySummaryDTO], days: [String]) -> [String: NutrientTotals] {
    var byDate = Dictionary(uniqueKeysWithValues: days.map { ($0, NutrientTotals.empty) })
    for row in rows {
      byDate[row.logDate, default: .empty] = byDate[row.logDate, default: .empty] + row.totals
    }
    return byDate
  }

  /// `logDate` の合計。読んでいなければ nil。
  ///
  /// 記録を読んだ日は記録から出す。週の集計は読んだ時点のもので、この画面で消した記録が
  /// 反映されない。記録を読んでいない日は、先に読んである週の集計を使う。
  static func totals(
    on logDate: String, logItems: [String: [LogItemDTO]], summaries: [String: NutrientTotals]
  ) -> NutrientTotals? {
    if let items = logItems[logDate] {
      return NutrientTotals(items: items.map(\.nutritionValues))
    }
    return summaries[logDate]
  }
}
