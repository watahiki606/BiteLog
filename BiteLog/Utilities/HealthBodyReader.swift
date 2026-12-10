import Foundation
import HealthKit

/// 種類ごとの、ここまで読んだという位置。HealthKit の `HKQueryAnchor` を保存できる形にしたもの。
typealias HealthBodyAnchors = [HealthBodyKind: Data]

/// 前回の続きから読んだ新しいサンプルと、読み終えたあとの位置。
struct HealthBodyBatch: Equatable {
  var samples: [HealthBodySample]
  var anchors: HealthBodyAnchors
}

/// ヘルスケアの体組成の読み取り。実物は `HealthKitBodyReader`。
/// HealthKit に触らずに取り込みの流れを確かめられるように切っている。
protocol HealthBodyReading {
  func requestAuthorization() async throws
  /// 前回 `commit` した位置より後のサンプルを読む。`commit` するまで位置は進まない
  func readNewSamples() async throws -> HealthBodyBatch
  /// 読んだぶんを送り終えたら、続きの位置を保存する
  func commit(_ anchors: HealthBodyAnchors)
}

/// 読むだけで、ヘルスケアには何も書かない。
///
/// 削除されたサンプルは見ない。BiteLog 側で消した測定を、ヘルスケアの削除に合わせて消し直す理由が無い。
struct HealthKitBodyReader: HealthBodyReading {
  private let store = HKHealthStore()
  private let defaults: UserDefaults

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
  }

  func requestAuthorization() async throws {
    try await store.requestAuthorization(
      toShare: [], read: Set(HealthBodyKind.allCases.map(Self.quantityType)))
  }

  func readNewSamples() async throws -> HealthBodyBatch {
    var batch = HealthBodyBatch(samples: [], anchors: [:])
    for kind in HealthBodyKind.allCases {
      let descriptor = HKAnchoredObjectQueryDescriptor(
        predicates: [.quantitySample(type: Self.quantityType(kind))],
        anchor: storedAnchor(kind))
      let result = try await descriptor.result(for: store)
      batch.samples += result.addedSamples.map { sample in
        HealthBodySample(
          kind: kind, start: sample.startDate,
          value: sample.quantity.doubleValue(for: Self.unit(kind)),
          sourceBundleID: sample.sourceRevision.source.bundleIdentifier)
      }
      batch.anchors[kind] = try NSKeyedArchiver.archivedData(
        withRootObject: result.newAnchor, requiringSecureCoding: true)
    }
    return batch
  }

  func commit(_ anchors: HealthBodyAnchors) {
    for (kind, data) in anchors { defaults.set(data, forKey: Self.anchorKey(kind)) }
  }

  // MARK: - 内側

  private func storedAnchor(_ kind: HealthBodyKind) -> HKQueryAnchor? {
    guard let data = defaults.data(forKey: Self.anchorKey(kind)) else { return nil }
    return try? NSKeyedUnarchiver.unarchivedObject(ofClass: HKQueryAnchor.self, from: data)
  }

  private static func anchorKey(_ kind: HealthBodyKind) -> String {
    "healthBodyAnchor.\(identifier(kind).rawValue)"
  }

  private static func identifier(_ kind: HealthBodyKind) -> HKQuantityTypeIdentifier {
    switch kind {
    case .bodyMass: return .bodyMass
    case .bodyFatPercentage: return .bodyFatPercentage
    case .leanBodyMass: return .leanBodyMass
    }
  }

  private static func quantityType(_ kind: HealthBodyKind) -> HKQuantityType {
    HKQuantityType(identifier(kind))
  }

  private static func unit(_ kind: HealthBodyKind) -> HKUnit {
    switch kind {
    case .bodyMass, .leanBodyMass: return .gramUnit(with: .kilo)
    case .bodyFatPercentage: return .percent()
    }
  }
}
