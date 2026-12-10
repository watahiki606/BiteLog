import Foundation
import Testing

@testable import BiteLog

/// ヘルスケアの取り込みの流れ。HealthKit の代わりに偽の読み取りを使う。
/// 数値はすべて架空。
@MainActor
struct HealthBodySyncTests {

  private static let inBody = "com.inbodyfitplus.appname"
  /// 2026-01-02 07:30:00 JST
  private static let morning = Date(timeIntervalSince1970: 1_767_306_600)

  private final class FakeReader: HealthBodyReading {
    var batch: HealthBodyBatch
    var authorizationRequests = 0
    var reads = 0
    var commits: [HealthBodyAnchors] = []
    var calls: [String] = []

    init(batch: HealthBodyBatch = HealthBodyBatch(samples: [], anchors: [:])) {
      self.batch = batch
    }

    func requestAuthorization() async throws {
      authorizationRequests += 1
      calls.append("authorize")
    }

    func readNewSamples() async throws -> HealthBodyBatch {
      reads += 1
      calls.append("read")
      // 並行して呼ばれたときに、読み取りが重なって見えるよう一度手放す
      await Task.yield()
      return batch
    }

    func commit(_ anchors: HealthBodyAnchors) {
      commits.append(anchors)
      calls.append("commit")
    }
  }

  private final class FakeStore: BodyMeasurementStore {
    var created: [BodyMeasurementCreateDTO] = []
    /// 先頭から順に使う結果。尽きたら成功
    var results: [Error?] = []

    func fetchBodyMeasurements(from: String, to: String) async throws -> [BodyMeasurementDTO] { [] }

    func createBodyMeasurement(_ dto: BodyMeasurementCreateDTO) async throws {
      created.append(dto)
      if !results.isEmpty, let error = results.removeFirst() { throw error }
    }

    func deleteBodyMeasurement(id: String) async throws {}
  }

  private static func batch(
    weights: [Double], anchor: Int = 1
  ) -> HealthBodyBatch {
    HealthBodyBatch(
      samples: weights.enumerated().map { index, weight in
        HealthBodySample(
          kind: .bodyMass, start: morning + Double(index) * 3600, value: weight,
          sourceBundleID: inBody)
      },
      anchors: [.bodyMass: Data([UInt8(anchor)])])
  }

  private static func defaults() -> UserDefaults {
    let defaults = UserDefaults(suiteName: "HealthBodySyncTests-\(UUID().uuidString)")!
    return defaults
  }

  private static func sync(
    reader: FakeReader, store: FakeStore, defaults: UserDefaults,
    onMakeReader: @escaping () -> Void = {}
  ) -> HealthBodySync {
    HealthBodySync(
      makeReader: {
        onMakeReader()
        return reader
      },
      store: store, defaults: defaults,
      timeZone: TimeZone(identifier: "Asia/Tokyo")!)
  }

  @Test func 取り込みを入れていなければヘルスケアに触らない() async {
    var madeReader = false
    let sync = Self.sync(
      reader: FakeReader(batch: Self.batch(weights: [60])), store: FakeStore(),
      defaults: Self.defaults(), onMakeReader: { madeReader = true })

    await sync.syncIfEnabled()

    #expect(!madeReader)
  }

  @Test func 入れたら許可を求めてから読み_送って位置を進める() async throws {
    let reader = FakeReader(batch: Self.batch(weights: [60, 61]))
    let store = FakeStore()
    let sync = Self.sync(reader: reader, store: store, defaults: Self.defaults())

    let saved = try await sync.enable()

    #expect(saved == 2)
    #expect(sync.isEnabled)
    #expect(reader.calls == ["authorize", "read", "commit"])
    #expect(store.created.map(\.weightKg) == [60, 61])
    #expect(reader.commits == [[.bodyMass: Data([1])]])
  }

  @Test func 入れたあとは記録の画面から取り込める() async throws {
    let reader = FakeReader(batch: Self.batch(weights: [60]))
    let store = FakeStore()
    let sync = Self.sync(reader: reader, store: store, defaults: Self.defaults())
    _ = try await sync.enable()
    reader.batch = Self.batch(weights: [62], anchor: 2)

    await sync.syncIfEnabled()

    #expect(store.created.map(\.weightKg) == [60, 62])
    #expect(reader.commits.last == [.bodyMass: Data([2])])
  }

  @Test func 切ったあとは読まない() async throws {
    let reader = FakeReader(batch: Self.batch(weights: [60]))
    let sync = Self.sync(reader: reader, store: FakeStore(), defaults: Self.defaults())
    _ = try await sync.enable()
    let readsBefore = reader.reads

    sync.disable()
    await sync.syncIfEnabled()

    #expect(!sync.isEnabled)
    #expect(reader.reads == readsBefore)
  }

  @Test func 既にある測定は送り済みとして位置を進める() async throws {
    let reader = FakeReader(batch: Self.batch(weights: [60, 61]))
    let store = FakeStore()
    store.results = [APIError.conflict(Data()), nil]
    let sync = Self.sync(reader: reader, store: store, defaults: Self.defaults())

    let saved = try await sync.enable()

    // 409 は新しく入った件数に数えない
    #expect(saved == 1)
    #expect(store.created.count == 2)
    #expect(reader.commits.count == 1)
  }

  @Test func 送れなかったら位置を進めず_次に同じ測定から読み直す() async throws {
    let reader = FakeReader(batch: Self.batch(weights: [60, 61]))
    let store = FakeStore()
    store.results = [nil, URLError(.notConnectedToInternet)]
    let sync = Self.sync(reader: reader, store: store, defaults: Self.defaults())

    await #expect(throws: URLError.self) { try await sync.enable() }
    #expect(reader.commits.isEmpty)

    // 次の機会。1件目は既に入っているので 409、2件目が入る
    store.results = [APIError.conflict(Data()), nil]
    await sync.syncIfEnabled()

    #expect(store.created.map(\.weightKg) == [60, 61, 60, 61])
    #expect(reader.commits.count == 1)
  }

  @Test func 記録の画面からの取り込みは失敗しても黙って終わる() async throws {
    let reader = FakeReader(batch: Self.batch(weights: [60]))
    let store = FakeStore()
    let sync = Self.sync(reader: reader, store: store, defaults: Self.defaults())
    _ = try await sync.enable()
    store.results = [URLError(.timedOut)]
    reader.batch = Self.batch(weights: [62], anchor: 2)

    await sync.syncIfEnabled()

    #expect(reader.commits.count == 1)
  }

  @Test func InBody以外の値は送らずに位置だけ進める() async throws {
    let reader = FakeReader(
      batch: HealthBodyBatch(
        samples: [
          HealthBodySample(
            kind: .bodyMass, start: Self.morning, value: 70, sourceBundleID: "com.apple.Health")
        ],
        anchors: [.bodyMass: Data([3])]))
    let store = FakeStore()
    let sync = Self.sync(reader: reader, store: store, defaults: Self.defaults())

    let saved = try await sync.enable()

    #expect(saved == 0)
    #expect(store.created.isEmpty)
    #expect(reader.commits == [[.bodyMass: Data([3])]])
  }

  @Test func 取り込みの最中に重ねて頼まれても読み取りは1回だけ() async throws {
    let reader = FakeReader(batch: Self.batch(weights: [60]))
    let store = FakeStore()
    let sync = Self.sync(reader: reader, store: store, defaults: Self.defaults())
    _ = try await sync.enable()
    let readsBefore = reader.reads
    reader.batch = Self.batch(weights: [62], anchor: 2)

    async let first: Void = sync.syncIfEnabled()
    async let second: Void = sync.syncIfEnabled()
    _ = await (first, second)

    #expect(reader.reads == readsBefore + 1)
    #expect(store.created.map(\.weightKg) == [60, 62])
  }
}
