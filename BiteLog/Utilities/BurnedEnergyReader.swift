import Foundation
import HealthKit

/// 1日の消費カロリーの内訳。ヘルスケアはこの2つを別々に記録する。
enum BurnedEnergyPart: CaseIterable {
  /// 安静時消費エネルギー。基礎代謝にあたる
  case resting
  /// アクティブエネルギー。動いて使った分
  case active
}

/// 1日に消費したカロリー (kcal)。
///
/// 画面に足し算として並べるので、整数に丸めてから足す。丸める前に足すと、並んだ数字と合計が1ずれることがある。
struct BurnedEnergy: Equatable {
  let resting: Int
  let active: Int

  var total: Int { resting + active }

  init(resting: Double, active: Double) {
    self.resting = Int(resting.rounded())
    self.active = Int(active.rounded())
  }
}

/// ヘルスケアの消費カロリーの読み取り。実物は `HealthKitBurnedEnergyReader`。
/// HealthKit に触らずに計算の流れを確かめられるように切っている。
protocol BurnedEnergyReading {
  func requestAuthorization() async throws
  /// `from` の日から `to` の日までの、1日ごとの合計 (kcal)。キーは日の始まり。記録の無い日は入らない
  func dailyTotals(of part: BurnedEnergyPart, from: Date, to: Date) async throws -> [Date: Double]
}

/// 読むだけで、ヘルスケアには何も書かない。
struct HealthKitBurnedEnergyReader: BurnedEnergyReading {
  private let store = HKHealthStore()

  func requestAuthorization() async throws {
    try await store.requestAuthorization(
      toShare: [], read: Set(BurnedEnergyPart.allCases.map(Self.quantityType)))
  }

  /// サンプルを自分で足さず、HealthKit の集計を使う。
  /// iPhone と Apple Watch が同じ時間を両方記録していても、集計なら重ねて数えない。
  func dailyTotals(of part: BurnedEnergyPart, from: Date, to: Date) async throws -> [Date: Double] {
    let calendar = Calendar.current
    let start = calendar.startOfDay(for: from)
    guard let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: to))
    else { return [:] }

    let descriptor = HKStatisticsCollectionQueryDescriptor(
      predicate: .quantitySample(
        type: Self.quantityType(part),
        predicate: HKQuery.predicateForSamples(withStart: start, end: end)),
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

  private static func quantityType(_ part: BurnedEnergyPart) -> HKQuantityType {
    switch part {
    case .resting: return HKQuantityType(.basalEnergyBurned)
    case .active: return HKQuantityType(.activeEnergyBurned)
    }
  }
}
