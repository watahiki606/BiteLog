import Foundation

/// 1日の消費カロリーのうち、食べられる量に足す分。
///
/// 目標のカロリーは1日に食べる量として決めてあり、安静時の消費も、ふだんの生活で動く分も入っている。
/// 消費をそのまま足すと二重に数えるので、ふだんの消費を超えた分だけを足す。
struct ActivityCredit: Equatable {
  /// その日のアクティブエネルギー (kcal)。安静時の消費は入らない
  let burned: Double
  /// 目標に入っているとみなす、ふだんの1日の消費 (kcal)
  let usual: Double

  var added: Double { max(burned - usual, 0) }
}

/// 反映を入れた人の、ある1日の状態。
enum ActivityDay: Equatable {
  case credit(ActivityCredit)
  /// ヘルスケアにその日の消費が無い
  case noRecord

  var added: Double {
    switch self {
    case .credit(let credit): return credit.added
    case .noRecord: return 0
    }
  }
}

/// ふだんの1日の消費を、直近の記録から決める。
enum UsualActivity {
  static let lookbackDays = 28
  static let minimumDays = 7

  /// 記録のある日の平均。10 kcal 単位に丸める。
  ///
  /// 途中の日を混ぜると低く出るので、`dailyTotals` には終わった日だけを渡す。
  /// 記録のある日が少ないと数日の偏りで決まってしまうので、7日に満たなければ決めない。
  static func average(of dailyTotals: some Collection<Double>) -> Double? {
    guard dailyTotals.count >= minimumDays else { return nil }
    let mean = dailyTotals.reduce(0, +) / Double(dailyTotals.count)
    return (mean / 10).rounded() * 10
  }
}
