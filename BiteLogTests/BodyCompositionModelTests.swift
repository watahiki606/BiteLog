import Combine
import Foundation
import Testing

@testable import BiteLog

/// 記録の画面の体組成カードが、いつ自動で探し始めていつ黙るか。
///
/// 測定の値はすべて架空。実際の記録は使っていない。
struct ScaleAutoStartTests {

  @Test func 新しい測定が入ったら続けてもう一度待つ() {
    // 連続で数回乗ることがある。1回で終わると2回目以降が本体に溜まるだけになる
    #expect(ScaleAutoStart.shouldRearm(savedNewMeasurement: true, isToday: true))
  }

  @Test func 引き取り済みの測定が返ってきただけなら待ち直さない() {
    // 体重計は引き取り済みのぶんも送ってくる。待ち直しても何も増えない
    #expect(!ScaleAutoStart.shouldRearm(savedNewMeasurement: false, isToday: true))
  }

  @Test func 過去の日を見ているときは待ち直さない() {
    #expect(!ScaleAutoStart.shouldRearm(savedNewMeasurement: true, isToday: false))
  }
}

/// カードの状態。CoreBluetooth には触らず、体組成計の役を差し替えて確かめる。
@MainActor
struct BodyCompositionModelTests {

  /// 体組成計の役。状態を好きなところへ動かせる
  private final class FakeScale: ScaleSession {
    let subject = CurrentValueSubject<TanitaScaleConnection.State, Never>(.idle)
    var stateStream: AnyPublisher<TanitaScaleConnection.State, Never> {
      subject.eraseToAnyPublisher()
    }
    var onMeasurement: ((TanitaBodyMeasurement) -> Void)?
    var startedWith: [TanitaScaleConnection.Timeouts] = []
    var stopCount = 0

    func start(timeouts: TanitaScaleConnection.Timeouts) {
      startedWith.append(timeouts)
      subject.send(.scanning)
    }

    func stop() {
      stopCount += 1
      subject.send(.idle)
    }
  }

  /// 取り込みの役。呼ばれた回数を数え、取り込んだつもりの測定を足せる
  private final class FakeHealthSync: HealthBodySyncing {
    var syncs = 0
    var onSync: () -> Void

    init(onSync: @escaping () -> Void = {}) { self.onSync = onSync }

    func syncIfEnabled() async {
      syncs += 1
      onSync()
    }
  }

  private final class FakeStore: BodyMeasurementStore {
    var stored: [BodyMeasurementDTO]
    var created: [BodyMeasurementCreateDTO] = []
    var fetchError: Error?

    init(stored: [BodyMeasurementDTO] = []) { self.stored = stored }

    var requestedRanges: [(from: String, to: String)] = []

    func fetchBodyMeasurements(from: String, to: String) async throws -> [BodyMeasurementDTO] {
      requestedRanges.append((from, to))
      if let fetchError { throw fetchError }
      return stored.filter { ($0.sourceDate ?? "") >= from && ($0.sourceDate ?? "") <= to }
    }

    var createError: Error?
    var createAttempts = 0

    func createBodyMeasurement(_ dto: BodyMeasurementCreateDTO) async throws {
      createAttempts += 1
      if let createError { throw createError }
      created.append(dto)
      // サーバーに入ったものは、次に取りに行ったときに返ってくる
      stored.append(
        BodyMeasurementDTO(
          id: UUID().uuidString, sourceDate: dto.sourceDate, measuredAt: dto.measuredAt,
          weightKg: dto.weightKg, bodyFatPercent: dto.bodyFatPercent,
          muscleMassKg: dto.muscleMassKg, muscleScore: dto.muscleScore,
          visceralFatLevel: dto.visceralFatLevel, basalMetabolismKcal: dto.basalMetabolismKcal,
          metabolicAge: dto.metabolicAge, boneMassKg: dto.boneMassKg,
          bodyWaterPercent: dto.bodyWaterPercent, leanBodyMassKg: dto.leanBodyMassKg))
    }

    var deleted: [String] = []

    func deleteBodyMeasurement(id: String) async throws {
      deleted.append(id)
      stored.removeAll { $0.id == id }
    }
  }

  private static let jst = TimeZone(identifier: "Asia/Tokyo")!
  /// 2026-01-02 07:30 JST
  private static let now = Date(timeIntervalSince1970: 1_767_306_600)

  /// 体重計から受け取った測定1件
  private static func received(weight: Double, at date: Date = now) -> TanitaBodyMeasurement {
    var measurement = TanitaBodyMeasurement()
    measurement.measuredAt = date
    measurement.weightKg = weight
    measurement.bodyFatPercent = 20.0
    return measurement
  }

  private static func measurement(
    day: String, at time: String = "00:00", weight: Double
  ) -> BodyMeasurementDTO {
    BodyMeasurementDTO(
      id: "\(day)T\(time)", sourceDate: day, measuredAt: "\(day)T\(time):00.000Z",
      weightKg: weight, bodyFatPercent: 20, muscleMassKg: nil, muscleScore: nil,
      visceralFatLevel: nil, basalMetabolismKcal: nil, metabolicAge: nil, boneMassKg: nil,
      bodyWaterPercent: nil, leanBodyMassKg: nil)
  }

  private static func defaults(paired: Bool) -> UserDefaults {
    let defaults = UserDefaults(suiteName: "BodyCompositionModelTests-\(UUID().uuidString)")!
    defaults.removePersistentDomain(forName: defaults.description)
    if paired {
      defaults.set(
        "00000000-0000-4000-8000-000000000000", forKey: TanitaScaleConnection.identifierKey)
    }
    return defaults
  }

  private static func model(
    scale: FakeScale, store: FakeStore, paired: Bool
  ) -> BodyCompositionModel {
    BodyCompositionModel(
      connection: scale, api: store, healthSync: FakeHealthSync(),
      defaults: defaults(paired: paired), timeZone: jst)
  }

  /// 記録の画面が出たときの流れ。読み込むだけで、探しはしない
  private static func appear(
    _ model: BodyCompositionModel, date: Date = now, now: Date = now
  ) async {
    await model.load(date: date, now: now)
  }

  @Test func 体組成計を登録していなければカードを出さない() async {
    let scale = FakeScale()
    let model = Self.model(scale: scale, store: FakeStore(), paired: false)

    await Self.appear(model)

    #expect(!model.isVisible)
  }

  @Test func 画面を開いただけでは探しに行かない() async {
    // 記録をつけに来ただけの人の端末で Bluetooth が動くのは筋が通らない
    let scale = FakeScale()
    let model = Self.model(scale: scale, store: FakeStore(), paired: true)

    await Self.appear(model)

    #expect(model.isVisible)
    #expect(scale.startedWith.isEmpty)
    #expect(model.activity == .idle)
  }

  @Test func 測るを押したときだけ探し始める() async {
    let scale = FakeScale()
    let model = Self.model(scale: scale, store: FakeStore(), paired: true)
    await Self.appear(model)

    model.measureByHand()

    #expect(scale.startedWith == [.manual])
    #expect(model.activity == .searching)
  }

  @Test func 同じ日に何度乗ってもすべてカードに出す() async {
    let scale = FakeScale()
    let store = FakeStore(stored: [
      Self.measurement(day: "2026-01-02", at: "03:00", weight: 60.9),
      Self.measurement(day: "2026-01-02", at: "12:00", weight: 61.9),
    ])
    let model = Self.model(scale: scale, store: store, paired: true)

    await Self.appear(model)

    #expect(model.summary?.measurements.count == 2)
    #expect(model.summary?.measurements.compactMap(\.weightKg) == [60.9, 61.9])
  }

  @Test func 過去の日では測るを押しても始まらない() async {
    // 体組成計は今の時刻を刻むので、過去の日に測っても意味がない
    let scale = FakeScale()
    let model = Self.model(scale: scale, store: FakeStore(), paired: true)
    // 2026-01-01 JST
    let yesterday = Self.now.addingTimeInterval(-86400)
    await Self.appear(model, date: yesterday)

    model.measureByHand()

    #expect(scale.startedWith.isEmpty)
  }

  @Test func 別の日へ移ったら探すのをやめる() async {
    let scale = FakeScale()
    let model = Self.model(scale: scale, store: FakeStore(), paired: true)
    await Self.appear(model)
    model.measureByHand()
    #expect(model.activity == .searching)

    await model.load(date: Self.now.addingTimeInterval(-86400), now: Self.now)

    #expect(scale.stopCount == 1)
    #expect(model.activity == .idle)
  }

  @Test func 測っていない過去の日にはカードごと出さない() async {
    let scale = FakeScale()
    let model = Self.model(scale: scale, store: FakeStore(), paired: true)
    let yesterday = Self.now.addingTimeInterval(-86400)

    await Self.appear(model, date: yesterday)

    // 体組成計は今の時刻を刻むので、過去の日に「測る」を出しても押せる意味が無い
    #expect(!model.isVisible)
    #expect(!model.canMeasure)
  }

  @Test func 測った過去の日は値だけ出す() async {
    let scale = FakeScale()
    let store = FakeStore(stored: [Self.measurement(day: "2026-01-01", weight: 60.8)])
    let model = Self.model(scale: scale, store: store, paired: true)
    let yesterday = Self.now.addingTimeInterval(-86400)

    await Self.appear(model, date: yesterday)

    #expect(model.isVisible)
    #expect(!model.canMeasure)
    #expect(model.summary?.measurements.last?.weightKg == 60.8)
  }

  @Test func 食事を記録して画面が読み直されても探さない() async {
    let scale = FakeScale()
    let model = Self.model(scale: scale, store: FakeStore(), paired: true)

    await Self.appear(model)
    await Self.appear(model)
    await Self.appear(model)

    #expect(scale.startedWith.isEmpty)
  }

  @Test func 測定を消せる() async {
    let scale = FakeScale()
    let target = Self.measurement(day: "2026-01-02", at: "03:00", weight: 60.9)
    let store = FakeStore(stored: [
      target, Self.measurement(day: "2026-01-02", at: "12:00", weight: 61.9),
    ])
    let model = Self.model(scale: scale, store: store, paired: true)
    await Self.appear(model)

    await model.delete(target)

    #expect(store.deleted == [target.id])
    #expect(model.summary?.measurements.compactMap(\.weightKg) == [61.9])
  }

  @Test func 続けて乗るかもしれないので測定のあともう一度待つ() async {
    // 連続で数回乗ることがある。1回受け取って終わると2回目以降が本体に溜まるだけになる
    let scale = FakeScale()
    let store = FakeStore()
    let model = Self.model(scale: scale, store: store, paired: true)
    await Self.appear(model)
    model.measureByHand()

    scale.onMeasurement?(Self.received(weight: 61.2))
    try? await Self.settle { store.created.count == 1 }
    scale.subject.send(.finished)

    #expect(scale.startedWith == [.manual, .automatic])
  }

  @Test func 引き取り済みの測定が返ってきただけなら待ち直さない() async {
    // 体重計は引き取り済みのぶんも送ってくる。待ち直しても何も増えないまま繰り返す
    let scale = FakeScale()
    let store = FakeStore()
    store.createError = APIError.conflict(Data())
    let model = Self.model(scale: scale, store: store, paired: true)
    await Self.appear(model)
    model.measureByHand()

    scale.onMeasurement?(Self.received(weight: 61.2))
    try? await Self.settle { store.createAttempts == 1 }
    scale.subject.send(.finished)

    #expect(scale.startedWith == [.manual])
  }

  @Test func 誰も乗らなければ待ち直さない() async {
    let scale = FakeScale()
    let model = Self.model(scale: scale, store: FakeStore(), paired: true)
    await Self.appear(model)
    model.measureByHand()

    scale.subject.send(.failed("体組成計が見つかりませんでした"))

    #expect(scale.startedWith == [.manual])
  }

  @Test func 傾向を出せるだけの範囲を取りに行く() async {
    let scale = FakeScale()
    let store = FakeStore()
    let model = Self.model(scale: scale, store: store, paired: true)

    await Self.appear(model)

    // 傾向は窓2つぶんを比べるので、その日の1件だけでは足りない
    #expect(store.requestedRanges.first?.to == "2026-01-02")
    #expect(store.requestedRanges.first!.from < "2026-01-02")
  }

  @Test func 自動で探して空振りしたことは画面に出さない() async {
    let scale = FakeScale()
    let model = Self.model(scale: scale, store: FakeStore(), paired: true)

    await Self.appear(model)
    scale.subject.send(.failed("体組成計が見つかりませんでした"))

    #expect(model.activity == .idle)
    #expect(model.manualFailure == nil)
  }

  @Test func 手で始めたときは失敗を伝える() async {
    let scale = FakeScale()
    let store = FakeStore(stored: [Self.measurement(day: "2026-01-02", weight: 61.2)])
    let model = Self.model(scale: scale, store: store, paired: true)
    await Self.appear(model)
    model.measureByHand()
    scale.subject.send(.failed("体組成計が見つかりませんでした"))

    #expect(scale.startedWith == [.manual])
    #expect(model.manualFailure == "体組成計が見つかりませんでした")
  }

  @Test func 登録が外れていたら測るを引っ込める() async {
    let scale = FakeScale()
    let defaults = Self.defaults(paired: true)
    let model = BodyCompositionModel(
      connection: scale, api: FakeStore(), healthSync: FakeHealthSync(), defaults: defaults,
      timeZone: Self.jst)
    await Self.appear(model)
    model.measureByHand()

    // 公式アプリで登録し直すと、体重計はこちらの識別子を知らないと返す。
    // 接続はそこで識別子を消してから失敗を流す
    defaults.removeObject(forKey: TanitaScaleConnection.identifierKey)
    scale.subject.send(.failed("体組成計の登録が外れています"))

    #expect(!model.canMeasure)
  }

  @Test func 乗るのを待っている間はそのことが分かる() async {
    let scale = FakeScale()
    let model = Self.model(scale: scale, store: FakeStore(), paired: true)
    await Self.appear(model)
    model.measureByHand()

    scale.subject.send(.waitingForStep)
    #expect(model.activity == .waitingForStep)

    scale.subject.send(.reading)
    #expect(model.activity == .reading)
  }

  @Test func 測定を受け取ったらサーバーへ送って画面に出す() async throws {
    let scale = FakeScale()
    let store = FakeStore()
    let model = Self.model(scale: scale, store: store, paired: true)
    await Self.appear(model)
    model.measureByHand()

    // 受け取ったら保存され、取り直した結果がカードに出る
    store.stored = [Self.measurement(day: "2026-01-02", weight: 61.2)]
    var received = TanitaBodyMeasurement()
    received.measuredAt = Self.now
    received.weightKg = 61.2
    received.bodyFatPercent = 20.0
    scale.onMeasurement?(received)

    try await Self.settle { store.created.count == 1 && model.summary?.measurements.isEmpty == false }

    #expect(store.created.first?.weightKg == 61.2)
    #expect(model.summary?.measurements.last?.weightKg == 61.2)
  }

  @Test func 測定が取れなくてもカードは黙って消える() async {
    let scale = FakeScale()
    let store = FakeStore()
    store.fetchError = APIError.serverError(500)
    let model = Self.model(scale: scale, store: store, paired: false)

    await Self.appear(model)

    #expect(!model.isVisible)
    #expect(model.manualFailure == nil)
  }

  // MARK: - 測り終えたら結果を開く

  @Test func 測り終えたらいま入った測定を開く() async throws {
    let scale = FakeScale()
    let store = FakeStore()
    let model = Self.model(scale: scale, store: store, paired: true)
    await Self.appear(model)
    model.measureByHand()

    scale.onMeasurement?(Self.received(weight: 61.2))
    scale.subject.send(.finished)
    try await Self.settle { model.newResult != nil }

    #expect(model.newResult?.weightKg == 61.2)
    // 開いても待ち受けは続ける。続けて乗る人がいる
    #expect(scale.startedWith == [.manual, .automatic])
  }

  @Test func 引き取り済みの測定が返ってきただけなら開かない() async throws {
    // 体重計は引き取り済みのぶんも送ってくる。前に見た結果をまた開くことになる
    let scale = FakeScale()
    let store = FakeStore()
    store.createError = APIError.conflict(Data())
    let model = Self.model(scale: scale, store: store, paired: true)
    await Self.appear(model)
    model.measureByHand()

    scale.onMeasurement?(Self.received(weight: 61.2))
    scale.subject.send(.finished)
    try await Self.settle { store.createAttempts == 1 && store.requestedRanges.count == 2 }

    #expect(model.newResult == nil)
  }

  @Test func 開いている間に続けて乗ったら新しい測定に切り替える() async throws {
    let scale = FakeScale()
    let store = FakeStore()
    let model = Self.model(scale: scale, store: store, paired: true)
    await Self.appear(model)
    model.measureByHand()
    scale.onMeasurement?(Self.received(weight: 61.2))
    scale.subject.send(.finished)
    try await Self.settle { model.newResult != nil }

    // 待ち受けに入ったまま、もう一人が乗る
    scale.onMeasurement?(Self.received(weight: 54.8, at: Self.now.addingTimeInterval(90)))
    scale.subject.send(.finished)
    try await Self.settle { model.newResult?.weightKg == 54.8 }

    #expect(scale.startedWith == [.manual, .automatic, .automatic])
  }

  @Test func 受け取りの途中でやめたら開かずに待ち直しもしない() async throws {
    // 画面を離れると探すのをやめる。離れた先で結果が開いたり、Bluetooth が動き続けたりしない
    let scale = FakeScale()
    let store = FakeStore()
    let model = Self.model(scale: scale, store: store, paired: true)
    await Self.appear(model)
    model.measureByHand()

    scale.onMeasurement?(Self.received(weight: 61.2))
    model.stop()
    try await Self.settle { store.created.count == 1 && model.summary?.measurements.count == 1 }

    #expect(model.newResult == nil)
    #expect(scale.startedWith == [.manual])
  }

  @Test func 保存まで済んでから切れても結果は開く() async throws {
    // 終わりの合図を送る前に切れることがある。測定は入っているので見せる
    let scale = FakeScale()
    let store = FakeStore()
    let model = Self.model(scale: scale, store: store, paired: true)
    await Self.appear(model)
    model.measureByHand()

    scale.onMeasurement?(Self.received(weight: 61.2))
    try await Self.settle { store.created.count == 1 && model.summary?.measurements.count == 1 }
    scale.subject.send(.failed("通信中に切断されました"))

    #expect(model.newResult?.weightKg == 61.2)
    // 切れたあとは待ち直さない
    #expect(scale.startedWith == [.manual])
  }

  @Test func 開いた測定は前日の同じ頃の回と比べる() async throws {
    let scale = FakeScale()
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
    let store = FakeStore(stored: [morning, night])
    let model = Self.model(scale: scale, store: store, paired: true)
    await Self.appear(model)
    model.measureByHand()

    scale.onMeasurement?(Self.received(weight: 61.2))
    scale.subject.send(.finished)
    try await Self.settle { model.newResult != nil }

    // 07:30 に乗ったので、前日の 07:20 と比べる
    #expect(model.reference(for: model.newResult!) == morning)
  }

  // MARK: - ヘルスケアからの取り込み

  @Test func 取り込みが済んでから取り直すので_取り込んだ測定が同じ読み込みでカードに出る() async {
    let store = FakeStore()
    let health = FakeHealthSync {
      store.stored.append(
        BodyMeasurementDTO(
          id: "inbody", sourceDate: "2026-01-02", measuredAt: "2026-01-01T22:00:00.000Z",
          weightKg: 60.4, bodyFatPercent: 21.5, muscleMassKg: nil, muscleScore: nil,
          visceralFatLevel: nil, basalMetabolismKcal: nil, metabolicAge: nil, boneMassKg: nil,
          bodyWaterPercent: nil, leanBodyMassKg: 47.4))
    }
    let model = BodyCompositionModel(
      connection: FakeScale(), api: store, healthSync: health,
      defaults: Self.defaults(paired: false), timeZone: Self.jst)

    await Self.appear(model)

    #expect(health.syncs == 1)
    #expect(model.isVisible)
    #expect(model.summary?.measurements.first?.leanBodyMassKg == 47.4)
    // 体組成計を登録していない人に、測る導線は出ない
    #expect(!model.canMeasure)
  }

  @Test func 取り込みを入れていない人の記録の画面はヘルスケアに触らず変わらない() async {
    var madeReader = false
    let defaults = Self.defaults(paired: true)
    let sync = HealthBodySync(
      makeReader: {
        madeReader = true
        fatalError("取り込みを入れていないのにヘルスケアを読もうとした")
      },
      store: FakeStore(), defaults: defaults)
    let store = FakeStore(stored: [Self.measurement(day: "2026-01-02", weight: 61.0)])
    let model = BodyCompositionModel(
      connection: FakeScale(), api: store, healthSync: sync, defaults: defaults,
      timeZone: Self.jst)

    await Self.appear(model)

    #expect(!madeReader)
    #expect(model.isVisible)
    #expect(model.canMeasure)
    #expect(model.summary?.measurements.map(\.weightKg) == [61.0])
  }

  // MARK: - 測定のシート

  @Test func 測るを押したらシートが開く() async {
    let scale = FakeScale()
    let model = Self.model(scale: scale, store: FakeStore(), paired: true)
    await Self.appear(model)
    #expect(!model.isMeasurementSheetPresented)

    model.measureByHand()

    #expect(model.isMeasurementSheetPresented)
    #expect(model.stage == .searching)
  }

  @Test func 過去の日では測るを押してもシートは開かない() async {
    let scale = FakeScale()
    let model = Self.model(scale: scale, store: FakeStore(), paired: true)
    await Self.appear(model, date: Self.now.addingTimeInterval(-86400))

    model.measureByHand()

    #expect(!model.isMeasurementSheetPresented)
  }

  @Test func 段階の画面でやめたら接続が止まりシートが閉じる() async {
    let scale = FakeScale()
    let model = Self.model(scale: scale, store: FakeStore(), paired: true)
    await Self.appear(model)
    model.measureByHand()
    scale.subject.send(.waitingForStep)

    model.stop()

    #expect(scale.stopCount == 1)
    #expect(!model.isMeasurementSheetPresented)
    #expect(model.activity == .idle)
  }

  @Test func シートを閉じても接続は止まらない() async {
    let scale = FakeScale()
    let model = Self.model(scale: scale, store: FakeStore(), paired: true)
    await Self.appear(model)
    model.measureByHand()
    scale.subject.send(.waitingForStep)

    model.dismissMeasurementSheet()

    #expect(!model.isMeasurementSheetPresented)
    #expect(scale.stopCount == 0)
    // 進み具合はカードの下段に残る
    #expect(model.activity == .waitingForStep)
  }

  @Test func 測っている途中でもう一度押したらシートを開き直すだけ() async {
    let scale = FakeScale()
    let model = Self.model(scale: scale, store: FakeStore(), paired: true)
    await Self.appear(model)
    model.measureByHand()
    scale.subject.send(.waitingForStep)
    model.dismissMeasurementSheet()

    model.measureByHand()

    #expect(model.isMeasurementSheetPresented)
    #expect(scale.startedWith == [.manual])
    #expect(model.activity == .waitingForStep)
  }

  @Test func 受け取ったあと保存より先に終わりが来ても受け取り中のまま見せて保存後に結果を開く() async throws {
    let scale = FakeScale()
    let store = FakeStore()
    let model = Self.model(scale: scale, store: store, paired: true)
    await Self.appear(model)
    model.measureByHand()
    scale.subject.send(.waitingForStep)
    scale.subject.send(.reading)

    scale.onMeasurement?(Self.received(weight: 61.2))
    // 保存はまだ終わっていない。終わりの合図だけが先に届く
    scale.subject.send(.finished)

    #expect(model.activity == .reading)
    #expect(model.stage == .reading)
    #expect(model.isMeasurementSheetPresented)
    #expect(model.newResult == nil)

    try await Self.settle { model.newResult != nil }

    #expect(model.newResult?.weightKg == 61.2)
    #expect(model.isMeasurementSheetPresented)
    #expect(scale.startedWith == [.manual, .automatic])
  }

  @Test func 手で始めて失敗したらシートは開いたまま失敗を出しもう一度測れる() async {
    let scale = FakeScale()
    let model = Self.model(scale: scale, store: FakeStore(), paired: true)
    await Self.appear(model)
    model.measureByHand()

    scale.subject.send(.failed("体組成計が見つかりませんでした"))

    #expect(model.isMeasurementSheetPresented)
    #expect(model.stage == .failed)
    #expect(model.manualFailure == "体組成計が見つかりませんでした")

    model.measureByHand()

    #expect(scale.startedWith == [.manual, .manual])
    #expect(model.stage == .searching)
    #expect(model.manualFailure == nil)
  }

  @Test func 失敗の画面を閉じたらシートが閉じる() async {
    let scale = FakeScale()
    let model = Self.model(scale: scale, store: FakeStore(), paired: true)
    await Self.appear(model)
    model.measureByHand()
    scale.subject.send(.failed("体組成計が見つかりませんでした"))

    model.dismissMeasurementSheet()

    #expect(!model.isMeasurementSheetPresented)
  }

  @Test func 閉じたあとで続けて乗ったらまた開いて新しい結果を出す() async throws {
    let scale = FakeScale()
    let store = FakeStore()
    let model = Self.model(scale: scale, store: store, paired: true)
    await Self.appear(model)
    model.measureByHand()
    scale.onMeasurement?(Self.received(weight: 61.2))
    scale.subject.send(.finished)
    try await Self.settle { model.newResult != nil }

    model.dismissMeasurementSheet()
    #expect(!model.isMeasurementSheetPresented)
    #expect(model.newResult == nil)

    scale.onMeasurement?(Self.received(weight: 54.8, at: Self.now.addingTimeInterval(90)))
    scale.subject.send(.finished)
    try await Self.settle { model.newResult?.weightKg == 54.8 }

    #expect(model.isMeasurementSheetPresented)
  }

  @Test func 引き取り済みの測定だけだったらシートを閉じる() async throws {
    let scale = FakeScale()
    let store = FakeStore()
    store.createError = APIError.conflict(Data())
    let model = Self.model(scale: scale, store: store, paired: true)
    await Self.appear(model)
    model.measureByHand()
    #expect(model.isMeasurementSheetPresented)

    scale.onMeasurement?(Self.received(weight: 61.2))
    scale.subject.send(.finished)
    // 保存の間は受け取り中のまま開いている
    #expect(model.isMeasurementSheetPresented)
    try await Self.settle { !model.isMeasurementSheetPresented }

    #expect(model.newResult == nil)
    #expect(model.activity == .idle)
  }

  @Test func 別の日へ移ったらシートも閉じる() async {
    let scale = FakeScale()
    let model = Self.model(scale: scale, store: FakeStore(), paired: true)
    await Self.appear(model)
    model.measureByHand()

    await model.load(date: Self.now.addingTimeInterval(-86400), now: Self.now)

    #expect(!model.isMeasurementSheetPresented)
  }

  @Test func 結果を開いたまま待ち受けだけやめられる() async throws {
    let scale = FakeScale()
    let store = FakeStore()
    let model = Self.model(scale: scale, store: store, paired: true)
    await Self.appear(model)
    model.measureByHand()
    scale.onMeasurement?(Self.received(weight: 61.2))
    scale.subject.send(.finished)
    try await Self.settle { model.newResult != nil }

    model.stop()

    #expect(scale.stopCount == 1)
    #expect(model.isMeasurementSheetPresented)
    #expect(model.newResult?.weightKg == 61.2)
  }

  @Test func 段階ごとに絵と見出しが違う() {
    let symbols = Set(MeasurementStage.allCases.map(\.content.symbol))
    let titles = Set(MeasurementStage.allCases.map(\.content.title))
    #expect(symbols.count == MeasurementStage.allCases.count)
    #expect(titles.count == MeasurementStage.allCases.count)
  }

  @Test func カードの1行はシートの見出しと同じ言葉を出す() {
    for stage in [MeasurementStage.searching, .waitingForStep, .reading] {
      #expect(stage.cardLine(waitingForNext: false) == stage.content.title)
    }
  }

  @Test func 結果を見ているときのカードの1行は乗り直せば切り替わると伝える() {
    let first = MeasurementStage.waitingForStep.cardLine(waitingForNext: false)
    let next = MeasurementStage.waitingForStep.cardLine(waitingForNext: true)
    #expect(first != nil)
    #expect(next != nil)
    #expect(first != next)
    // 失敗の文面はカードが失敗そのものを出すので、1行は持たない
    #expect(MeasurementStage.failed.cardLine(waitingForNext: false) == nil)
  }

  /// `onMeasurement` は `Task` を作って抜けるので、結果が揃うまで待つ
  private static func settle(
    _ condition: @MainActor () -> Bool, attempts: Int = 100
  ) async throws {
    for _ in 0..<attempts {
      if condition() { return }
      try await Task.sleep(nanoseconds: 10_000_000)
    }
    Issue.record("待っていた状態にならなかった")
  }
}
