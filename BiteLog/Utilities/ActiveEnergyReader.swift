import Foundation
import HealthKit

/// ヘルスケアのアクティブエネルギーの読み取り。実物は `HealthKitActiveEnergyReader`。
/// HealthKit に触らずに計算の流れを確かめられるように切っている。
protocol ActiveEnergyReading {
  func requestAuthorization() async throws
  /// `from` の日から `to` の日までの、1日ごとの合計 (kcal)。キーは日の始まり。記録の無い日は入らない
  func dailyTotals(from: Date, to: Date) async throws -> [Date: Double]
}

/// 読むだけで、ヘルスケアには何も書かない。
struct HealthKitActiveEnergyReader: ActiveEnergyReading {
  private let store = HKHealthStore()
  private let type = HKQuantityType(.activeEnergyBurned)

  func requestAuthorization() async throws {
    try await store.requestAuthorization(toShare: [], read: [type])
  }

  /// サンプルを自分で足さず、HealthKit の集計を使う。
  /// iPhone と Apple Watch が同じ時間を両方記録していても、集計なら重ねて数えない。
  func dailyTotals(from: Date, to: Date) async throws -> [Date: Double] {
    let calendar = Calendar.current
    let start = calendar.startOfDay(for: from)
    guard let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: to))
    else { return [:] }

    let descriptor = HKStatisticsCollectionQueryDescriptor(
      predicate: .quantitySample(
        type: type, predicate: HKQuery.predicateForSamples(withStart: start, end: end)),
      options: .cumulativeSum,
      anchorDate: start,
      intervalComponents: DateComponents(day: 1))
    let collection = try await descriptor.result(for: store)

    var totals: [Date: Double] = [:]
    for day in collection.statistics() where day.startDate >= start && day.startDate < end {
      totals[calendar.startOfDay(for: day.startDate)] =
        day.sumQuantity()?.doubleValue(for: .kilocalorie())
    }
    return totals
  }
}
