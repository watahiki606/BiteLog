import Foundation
import Testing

@testable import BiteLog

/// 記録の画面の体組成カードの状態。測定の値はすべて架空。実際の記録は使っていない。
@MainActor
struct BodyCompositionModelTests {

  /// 取り込みの役。呼ばれた回数を数え、取り込んだつもりの測定を足せる
  private final class FakeHealthSync: HealthBodySyncing {
    var isEnabled: Bool
    var syncs = 0
    var onSync: () -> Void

    init(isEnabled: Bool = false, onSync: @escaping () -> Void = {}) {
      self.isEnabled = isEnabled
      self.onSync = onSync
    }

    func syncIfEnabled() async {
      syncs += 1
      onSync()
    }
  }

  private final class FakeStore: BodyMeasurementStore {
    var stored: [BodyMeasurementDTO]
    var fetchError: Error?
    var deleteError: Error?
    var requestedRanges: [(from: String, to: String)] = []
    var deleted: [String] = []

    init(stored: [BodyMeasurementDTO] = []) { self.stored = stored }

    func fetchBodyMeasurements(from: String, to: String) async throws -> [BodyMeasurementDTO] {
      requestedRanges.append((from, to))
      if let fetchError { throw fetchError }
      return stored.filter { ($0.sourceDate ?? "") >= from && ($0.sourceDate ?? "") <= to }
    }

    func createBodyMeasurement(_ dto: BodyMeasurementCreateDTO) async throws {}

    func deleteBodyMeasurement(id: String) async throws {
      if let deleteError { throw deleteError }
      deleted.append(id)
      stored.removeAll { $0.id == id }
    }
  }

  private static let jst = TimeZone(identifier: "Asia/Tokyo")!
  /// 2026-01-02 07:30 JST
  private static let now = Date(timeIntervalSince1970: 1_767_306_600)

  private static func measurement(
    day: String, at time: String = "00:00", weight: Double? = 60.0, muscleMassKg: Double? = nil,
    leanBodyMassKg: Double? = nil
  ) -> BodyMeasurementDTO {
    BodyMeasurementDTO(
      id: "\(day)T\(time)", sourceDate: day, measuredAt: "\(day)T\(time):00.000Z",
      weightKg: weight, bodyFatPercent: 20, muscleMassKg: muscleMassKg, muscleScore: nil,
      visceralFatLevel: nil, basalMetabolismKcal: nil, metabolicAge: nil, boneMassKg: nil,
      bodyWaterPercent: nil, leanBodyMassKg: leanBodyMassKg)
  }

  private static func model(
    store: FakeStore = FakeStore(), health: FakeHealthSync? = nil
  ) -> BodyCompositionModel {
    BodyCompositionModel(api: store, healthSync: health ?? FakeHealthSync(), timeZone: jst)
  }

  // MARK: - カードを出すか

  @Test func 体組成を持たず取り込みも入れていない人にはカードを出さない() async {
    let model = Self.model()

    await model.load(date: Self.now)

    #expect(!model.isVisible)
  }

  @Test func 取り込みを入れた人には測定が無くてもカードを出す() async {
    let model = Self.model(health: FakeHealthSync(isEnabled: true))

    await model.load(date: Self.now)

    #expect(model.isVisible)
    #expect(model.isEmpty)
  }

  @Test func 取り込みを入れていなくても昔の測定があればカードを出す() async {
    // TANITA の体重計で測った記録は、筋肉量などが入っていて除脂肪量は無い
    let store = FakeStore(stored: [
      Self.measurement(day: "2025-12-20", weight: 61.0, muscleMassKg: 47.0)
    ])
    let model = Self.model(store: store)

    await model.load(date: Self.now)

    #expect(model.isVisible)
    #expect(!model.isEmpty)
    #expect(model.summary?.lastMeasured?.daysAgo == 13)
  }

  @Test func 読み込みが終わるまでは空とは言わない() {
    let model = Self.model(health: FakeHealthSync(isEnabled: true))

    #expect(model.isVisible)
    #expect(!model.isEmpty)
  }

  @Test func 測定が取れなくても取り込みの無い人のカードは黙って消える() async {
    let store = FakeStore()
    store.fetchError = APIError.serverError(500)
    let model = Self.model(store: store)

    await model.load(date: Self.now)

    #expect(!model.isVisible)
    #expect(model.deleteFailure == nil)
  }

  // MARK: - カードに出すもの

  @Test func 同じ日に何度測ってもすべてカードに出す() async {
    let store = FakeStore(stored: [
      Self.measurement(day: "2026-01-02", at: "03:00", weight: 60.9),
      Self.measurement(day: "2026-01-02", at: "12:00", weight: 61.9),
    ])
    let model = Self.model(store: store)

    await model.load(date: Self.now)

    #expect(model.summary?.measurements.compactMap(\.weightKg) == [60.9, 61.9])
  }

  @Test func 測っていない日は前回の値を出す() async {
    let store = FakeStore(stored: [Self.measurement(day: "2026-01-01", weight: 60.8)])
    let model = Self.model(store: store)

    await model.load(date: Self.now)

    #expect(model.summary?.measurements.isEmpty == true)
    #expect(model.summary?.lastMeasured?.weightKg == 60.8)
    #expect(model.summary?.lastMeasured?.daysAgo == 1)
  }

  @Test func 傾向を出せるだけの範囲を取りに行く() async {
    let store = FakeStore()
    let model = Self.model(store: store)

    await model.load(date: Self.now)

    // 傾向は窓2つぶんを比べるので、その日の1件だけでは足りない
    #expect(store.requestedRanges.first?.to == "2026-01-02")
    #expect(store.requestedRanges.first!.from < "2026-01-02")
  }

  @Test func 開いた測定は前日の同じ頃の回と比べる() async throws {
    // 2026-01-01 の 07:20 JST と 22:00 JST
    let morning = BodyMeasurementDTO(
      id: "morning", sourceDate: "2026-01-01", measuredAt: "2025-12-31T22:20:00.000Z",
      weightKg: 61.6, bodyFatPercent: 20, muscleMassKg: nil, muscleScore: nil,
      visceralFatLevel: nil, basalMetabolismKcal: nil, metabolicAge: nil, boneMassKg: nil,
      bodyWaterPercent: nil, leanBodyMassKg: nil)
    let night = BodyMeasurementDTO(
      id: "night", sourceDate: "2026-01-01", measuredAt: "2026-01-01T13:00:00.000Z",
      weightKg: 62.4, bodyFatPercent: 20, muscleMassKg: nil, muscleScore: nil,
      visceralFatLevel: nil, basalMetabolismKcal: nil, metabolicAge: nil, boneMassKg: nil,
      bodyWaterPercent: nil, leanBodyMassKg: nil)
    // 07:30 JST に測った回
    let today = BodyMeasurementDTO(
      id: "today", sourceDate: "2026-01-02", measuredAt: "2026-01-01T22:30:00.000Z",
      weightKg: 61.2, bodyFatPercent: 20, muscleMassKg: nil, muscleScore: nil,
      visceralFatLevel: nil, basalMetabolismKcal: nil, metabolicAge: nil, boneMassKg: nil,
      bodyWaterPercent: nil, leanBodyMassKg: nil)
    let model = Self.model(store: FakeStore(stored: [morning, night, today]))
    await model.load(date: Self.now)

    #expect(model.reference(for: today) == morning)
  }

  // MARK: - 消す

  @Test func 測定を消せる() async {
    let target = Self.measurement(day: "2026-01-02", at: "03:00", weight: 60.9)
    let store = FakeStore(stored: [
      target, Self.measurement(day: "2026-01-02", at: "12:00", weight: 61.9),
    ])
    let model = Self.model(store: store)
    await model.load(date: Self.now)

    await model.delete(target)

    #expect(store.deleted == [target.id])
    #expect(model.summary?.measurements.compactMap(\.weightKg) == [61.9])
    #expect(model.deleteFailure == nil)
  }

  @Test func 消せなかったら伝えて行は残す() async {
    let target = Self.measurement(day: "2026-01-02", at: "03:00", weight: 60.9)
    let store = FakeStore(stored: [target])
    store.deleteError = APIError.serverError(500)
    let model = Self.model(store: store)
    await model.load(date: Self.now)

    await model.delete(target)

    #expect(model.deleteFailure != nil)
    #expect(model.summary?.measurements.map(\.id) == [target.id])
  }

  // MARK: - ヘルスケアからの取り込み

  @Test func 取り込みが済んでから取り直すので_取り込んだ測定が同じ読み込みでカードに出る() async {
    let store = FakeStore()
    let health = FakeHealthSync(isEnabled: true) {
      store.stored.append(
        Self.measurement(day: "2026-01-02", at: "07:00", weight: 60.4, leanBodyMassKg: 47.4))
    }
    let model = Self.model(store: store, health: health)

    await model.load(date: Self.now)

    #expect(health.syncs == 1)
    #expect(model.isVisible)
    #expect(!model.isEmpty)
    #expect(model.summary?.measurements.first?.leanBodyMassKg == 47.4)
  }

  @Test func 取り込みを入れていない人の記録の画面はヘルスケアに触らない() async {
    var madeReader = false
    let defaults = UserDefaults(suiteName: "BodyCompositionModelTests-\(UUID().uuidString)")!
    let sync = HealthBodySync(
      makeReader: {
        madeReader = true
        fatalError("取り込みを入れていないのにヘルスケアを読もうとした")
      },
      store: FakeStore(), defaults: defaults)
    let store = FakeStore(stored: [Self.measurement(day: "2026-01-02", weight: 61.0)])
    let model = BodyCompositionModel(api: store, healthSync: sync, timeZone: Self.jst)

    await model.load(date: Self.now)

    #expect(!madeReader)
    #expect(model.isVisible)
  }
}
