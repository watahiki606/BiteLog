import Foundation
import HealthKit

/// ヘルスケアの栄養の読み書き。実物は `HealthKitNutritionStore`。
/// HealthKit に触らずに書き込みの流れを確かめられるように切っている。
protocol HealthNutritionStoring {
  func requestAuthorization() async throws
  /// 書き込みを許可されている項目
  func writableTypes() -> Set<HKQuantityTypeIdentifier>
  /// BiteLog が書いた値のうち、時刻が `interval` に入るもの
  func stored(in interval: DateInterval) async throws -> [StoredHealthNutrition]
  /// BiteLog が書いた値の、いちばん古い時刻からいちばん新しい時刻まで。1つも無ければ nil
  func storedInterval() async throws -> DateInterval?
  func apply(_ changes: HealthNutritionChanges) async throws
  /// BiteLog が書いた栄養をすべて消す。書き込みを許可されていない項目があれば `HealthNutritionDeleteError`
  func deleteAll() async throws
}

/// 書き込みの許可が無い項目は、自分が書いた値でも消せない。
///
/// 許可が無いと値を読むこともできず、前に書いた値が残っているかどうかも分からない
struct HealthNutritionDeleteError: LocalizedError {
  var errorDescription: String? {
    NSLocalizedString("NutritionWrite.DeleteNotAllowed", comment: "Some nutrition could not be deleted")
  }
}

/// 書き込みの許可だけで動く。自分が書いた値は、読み取りの許可が無くても読める。
struct HealthKitNutritionStore: HealthNutritionStoring {
  /// 記録の日を値に添えるときの名前。ヘルスケアの詳細の画面にも出る
  private static let logDateKey = "BiteLogDate"

  private let store = HKHealthStore()

  func requestAuthorization() async throws {
    try await store.requestAuthorization(
      toShare: Set(HealthNutrition.types.map { HKQuantityType($0) }), read: [])
  }

  func writableTypes() -> Set<HKQuantityTypeIdentifier> {
    HealthNutrition.types.filter {
      store.authorizationStatus(for: HKQuantityType($0)) == .sharingAuthorized
    }
  }

  func stored(in interval: DateInterval) async throws -> [StoredHealthNutrition] {
    let samples = try await ownSamples(
      of: writableTypes(),
      predicate: HKQuery.predicateForSamples(withStart: interval.start, end: interval.end))
    return samples.compactMap(Self.entry)
  }

  func storedInterval() async throws -> DateInterval? {
    guard let first = try await ownSamples(of: writableTypes(), order: .forward, limit: 1).first,
      let last = try await ownSamples(of: writableTypes(), order: .reverse, limit: 1).first
    else { return nil }
    return DateInterval(start: first.startDate, end: last.startDate)
  }

  func apply(_ changes: HealthNutritionChanges) async throws {
    for (type, entries) in Dictionary(grouping: changes.deletes, by: \.sample.key.type) {
      try await store.deleteObjects(
        of: HKQuantityType(type),
        predicate: HKQuery.predicateForObjects(with: Set(entries.map(\.uuid))))
    }
    if !changes.saves.isEmpty {
      try await store.save(changes.saves.map { Self.object($0.sample, version: $0.version) })
    }
  }

  func deleteAll() async throws {
    for type in writableTypes() {
      try await store.deleteObjects(of: HKQuantityType(type), predicate: Self.ownObjects)
    }
    let isDenied = HealthNutrition.types.contains {
      store.authorizationStatus(for: HKQuantityType($0)) == .sharingDenied
    }
    if isDenied {
      throw HealthNutritionDeleteError()
    }
  }

  // MARK: - 内側

  private static var ownObjects: NSPredicate { HKQuery.predicateForObjects(from: .default()) }

  private func ownSamples(
    of types: Set<HKQuantityTypeIdentifier>, predicate: NSPredicate? = nil,
    order: SortOrder = .forward, limit: Int? = nil
  ) async throws -> [HKQuantitySample] {
    guard !types.isEmpty else { return [] }
    let predicate = NSCompoundPredicate(
      andPredicateWithSubpredicates: [Self.ownObjects, predicate].compactMap { $0 })
    return try await HKSampleQueryDescriptor(
      predicates: types.map { .quantitySample(type: HKQuantityType($0), predicate: predicate) },
      sortDescriptors: [SortDescriptor(\.startDate, order: order)],
      limit: limit
    ).result(for: store)
  }

  private static func object(_ sample: HealthNutritionSample, version: Int) -> HKQuantitySample {
    var metadata: [String: Any] = [
      HKMetadataKeySyncIdentifier:
        "\(sample.key.recordID.uuidString)|\(sample.key.type.rawValue)",
      HKMetadataKeySyncVersion: version,
      logDateKey: sample.logDate,
    ]
    if !sample.foodName.isEmpty { metadata[HKMetadataKeyFoodType] = sample.foodName }
    return HKQuantitySample(
      type: HKQuantityType(sample.key.type), quantity: sample.quantity, start: sample.date,
      end: sample.date, metadata: metadata)
  }

  private static func entry(_ object: HKQuantitySample) -> StoredHealthNutrition? {
    let metadata = object.metadata ?? [:]
    guard let identifier = metadata[HKMetadataKeySyncIdentifier] as? String,
      let recordID = identifier.split(separator: "|").first.flatMap({ UUID(uuidString: String($0)) }),
      let version = metadata[HKMetadataKeySyncVersion] as? Int,
      let logDate = metadata[logDateKey] as? String
    else { return nil }
    return StoredHealthNutrition(
      uuid: object.uuid, version: version,
      sample: HealthNutritionSample(
        key: .init(
          recordID: recordID,
          type: HKQuantityTypeIdentifier(rawValue: object.quantityType.identifier)),
        logDate: logDate, date: object.startDate,
        foodName: metadata[HKMetadataKeyFoodType] as? String ?? "", quantity: object.quantity))
  }
}
