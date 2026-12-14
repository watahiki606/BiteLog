import Foundation
import HealthKit
import Testing

@testable import BiteLog

/// 食事の記録をヘルスケアに書く流れ。HealthKit の代わりに、同じ決まりで値を置き換える偽物を使う。
/// 食品と数値はすべて架空。
@MainActor
struct HealthNutritionSyncTests {

  // MARK: - 項目と単位

  @Test func 食塩相当量はナトリウムに直して書く() throws {
    // 食塩相当量 2.54g は、ナトリウム 1g = 1000mg
    let sodium = try #require(Self.quantities([.saltEquivalent: 2.54])[.dietarySodium])
    #expect(abs(sodium.doubleValue(for: .gramUnit(with: .milli)) - 1000) < 1e-6)
  }

  @Test func 糖質は食物繊維を足して炭水化物として書き_糖分には書かない() throws {
    let quantities = Self.quantities([.netCarbs: 30, .dietaryFiber: 5])

    #expect(quantities[.dietaryCarbohydrates]?.doubleValue(for: .gram()) == 35)
    #expect(quantities[.dietaryFiber]?.doubleValue(for: .gram()) == 5)
    #expect(quantities[.dietarySugar] == nil)
  }

  @Test func ミリグラムとマイクログラムを取り違えない() throws {
    let quantities = Self.quantities([.vitaminC: 100, .vitaminD: 8.5, .calories: 250])

    let vitaminC = try #require(quantities[.dietaryVitaminC]).doubleValue(for: .gram())
    let vitaminD = try #require(quantities[.dietaryVitaminD]).doubleValue(for: .gram())
    #expect(abs(vitaminC - 0.1) < 1e-12)
    #expect(abs(vitaminD - 0.000_008_5) < 1e-15)
    #expect(quantities[.dietaryEnergyConsumed]?.doubleValue(for: .kilocalorie()) == 250)
  }

  @Test func 分からない栄養素と0は書かない() {
    #expect(Set(Self.quantities([.calories: 100, .fat: 0]).keys) == [.dietaryEnergyConsumed])
  }

  @Test func ヘルスケアに同じ意味の項目が無い脂肪酸のほかは_どの栄養素も別々の項目に書く() {
    let everything = NutrientAmounts(
      Dictionary(uniqueKeysWithValues: NutrientID.allCases.map { ($0, 1) }))

    #expect(
      HealthNutrition.quantities(in: everything).count == NutrientID.allCases.count - 2)
    #expect(HealthNutrition.type(for: .n3FattyAcids) == nil)
    #expect(HealthNutrition.type(for: .n6FattyAcids) == nil)
  }

  @Test func 時刻が記録の日から外れていれば_同じ時刻のまま記録の日へ移す() throws {
    let item = Self.item(day: 0, timestamp: Self.date(day: -1, hour: 23))
    let sample = try #require(HealthNutritionSample.samples(of: item).first)
    #expect(sample.date == Self.date(day: 0, hour: 23))
  }

  // MARK: - 書き込みの流れ

  @Test func 入れると今日からの記録だけを書く() async throws {
    let world = World()
    world.source.items = [Self.item(day: 0), Self.item(day: -1)]

    #expect(try await world.sync.enable())

    #expect(world.sync.range == .since(Self.logDate(0)))
    #expect(Set(world.store.entries.map(\.sample.logDate)) == [Self.logDate(0)])
  }

  @Test func 過去の記録も書くと_すべての日がそろう() async throws {
    let world = World()
    world.source.items = [Self.item(day: 0), Self.item(day: -1), Self.item(day: -400)]
    _ = try await world.sync.enable()

    try await world.sync.includePast()

    #expect(world.sync.range == .all)
    #expect(
      Set(world.store.entries.map(\.sample.logDate))
        == [Self.logDate(0), Self.logDate(-1), Self.logDate(-400)])
  }

  @Test func 同じ日を何度そろえても二重にならず_書き直しもしない() async throws {
    let world = World()
    world.source.items = [Self.item(day: 0)]
    _ = try await world.sync.enable()
    let saves = world.store.saveCount

    try await world.change(0)
    try await world.change(0)

    #expect(world.calories == [200])
    #expect(world.store.saveCount == saves)
  }

  @Test func 記録の量を直すと_値が置き換わる() async throws {
    let world = World()
    let id = UUID()
    world.source.items = [Self.item(id: id, day: 0, calories: 200)]
    _ = try await world.sync.enable()

    world.source.items = [Self.item(id: id, day: 0, calories: 350)]
    try await world.change(0)

    #expect(world.calories == [350])
  }

  @Test func 分からなくなった栄養素の値は消える() async throws {
    let world = World()
    let id = UUID()
    world.source.items = [Self.item(id: id, day: 0, added: [.iron: 3])]
    _ = try await world.sync.enable()
    #expect(world.types.contains(.dietaryIron))

    world.source.items = [Self.item(id: id, day: 0)]
    try await world.change(0)

    #expect(!world.types.contains(.dietaryIron))
    #expect(world.calories == [200])
  }

  @Test func 記録を消すと_その記録の値だけが消える() async throws {
    let world = World()
    let kept = Self.item(day: 0, calories: 120)
    world.source.items = [kept, Self.item(day: 0, calories: 340)]
    _ = try await world.sync.enable()

    world.source.items = [kept]
    try await world.change(0)

    #expect(world.calories == [120])
  }

  @Test(arguments: [[0, -1], [-1, 0]])
  func 記録を別の日へ移すと_前の日に残らない(order: [Int]) async throws {
    let world = World()
    let id = UUID()
    world.source.items = [Self.item(id: id, day: 0)]
    _ = try await world.sync.enable()
    try await world.sync.includePast()

    world.source.items = [Self.item(id: id, day: -1)]
    for day in order { try await world.change(day) }

    #expect(world.calories == [200])
    #expect(Set(world.store.entries.map(\.sample.logDate)) == [Self.logDate(-1)])
  }

  @Test func 書き始めた日より前の記録を直しても書かない() async throws {
    let world = World()
    _ = try await world.sync.enable()

    world.source.items = [Self.item(day: -5)]
    try await world.change(-5)

    #expect(world.store.entries.isEmpty)
  }

  @Test func 食品の値を直すと_過去の記録の値も変わる() async throws {
    let world = World()
    let ids = [UUID(), UUID()]
    world.source.items = [Self.item(id: ids[0], day: 0), Self.item(id: ids[1], day: -60)]
    _ = try await world.sync.enable()
    try await world.sync.includePast()

    world.source.items = [
      Self.item(id: ids[0], day: 0, calories: 210), Self.item(id: ids[1], day: -60, calories: 210),
    ]
    world.sync.recordsChanged()
    try await world.settle()

    #expect(world.calories == [210, 210])
  }

  @Test func 記録をすべて消すと_値もすべて消える() async throws {
    let world = World()
    world.source.items = [Self.item(day: 0), Self.item(day: -60)]
    _ = try await world.sync.enable()
    try await world.sync.includePast()

    world.source.items = []
    world.sync.recordsChanged()
    try await world.settle()

    #expect(world.store.entries.isEmpty)
  }

  @Test func 許可されていない項目は書かない() async throws {
    let world = World()
    world.store.writable = [.dietaryEnergyConsumed]
    world.source.items = [Self.item(day: 0)]

    #expect(try await world.sync.enable())

    #expect(world.types == [.dietaryEnergyConsumed])
  }

  @Test func どの項目も許可されなければ入らない() async throws {
    let world = World()
    world.store.writable = []

    #expect(try await !world.sync.enable())

    #expect(world.sync.range == nil)
  }

  @Test func 入れていなければヘルスケアにもサーバーにも触らない() async throws {
    let world = World()
    world.source.items = [Self.item(day: 0)]

    world.sync.resume()
    world.sync.dayChanged(Self.logDate(0))
    world.sync.recordsChanged()
    try await world.settle()

    #expect(world.source.fetchCount == 0)
    #expect(world.store.touchCount == 0)
  }

  @Test func 切って残すと_そのあとの記録は書かず_書いた値は残る() async throws {
    let world = World()
    world.source.items = [Self.item(day: 0)]
    _ = try await world.sync.enable()

    world.sync.disable()
    world.source.items.append(Self.item(day: 0, calories: 999))
    try await world.change(0)

    #expect(world.calories == [200])
  }

  @Test func 切って消すと_書いた値がすべて消える() async throws {
    let world = World()
    world.source.items = [Self.item(day: 0), Self.item(day: -60)]
    _ = try await world.sync.enable()
    try await world.sync.includePast()

    try await world.sync.disableAndDelete()

    #expect(world.sync.range == nil)
    #expect(world.store.entries.isEmpty)
  }

  @Test func 残して切ったあと入れ直すと_残っていた日から続ける() async throws {
    let world = World()
    let id = UUID()
    world.source.items = [Self.item(id: id, day: -40)]
    _ = try await world.sync.enable()
    try await world.sync.includePast()
    world.sync.disable()

    world.source.items = [Self.item(id: id, day: -40, calories: 260)]
    _ = try await world.sync.enable()

    #expect(world.sync.range == .since(Self.logDate(-40)))
    #expect(world.calories == [260])
  }

  @Test func 別のアカウントに替わったら_前の人の値に触らず書き込みを止める() async throws {
    let world = World()
    world.source.items = [Self.item(day: 0)]
    _ = try await world.sync.enable()

    world.account.userID = "user-b"
    world.source.items = [Self.item(day: 0, calories: 999)]
    try await world.change(0)
    world.sync.resume()
    try await world.settle()

    #expect(world.calories == [200])
    #expect(world.sync.range == nil)
  }

  @Test func サインアウトしている間は書かず_同じ人が戻れば続ける() async throws {
    let world = World()
    _ = try await world.sync.enable()

    world.account.userID = nil
    world.source.items = [Self.item(day: 0)]
    world.sync.resume()
    try await world.change(0)
    #expect(world.store.entries.isEmpty)

    world.account.userID = "user-a"
    try await world.change(0)
    #expect(world.calories == [200])
  }

  // MARK: - 読む量

  @Test func 合計が同じ日は_記録を読み直さない() async throws {
    let world = World()
    let changed = UUID()
    world.source.items = [Self.item(day: -2), Self.item(id: changed, day: -3)]
    _ = try await world.sync.enable()
    try await world.sync.includePast()
    world.source.daysRead = []

    world.source.items[1] = Self.item(id: changed, day: -3, calories: 480)
    world.sync.recordsChanged()
    try await world.settle()

    #expect(world.source.daysRead == [Self.logDate(-3)])
    #expect(world.calories == [200, 480])
  }

  @Test func 何年も記録の無い期間があっても_その前の記録まで書く() async throws {
    let world = World()
    world.source.items = [Self.item(day: 0), Self.item(day: -1500), Self.item(day: -1501)]
    _ = try await world.sync.enable()

    try await world.sync.includePast()

    #expect(world.calories == [200, 200, 200])
  }

  @Test func 合計から漏れた日でも_記録が残っていれば消さない() async throws {
    let world = World()
    world.source.items = [Self.item(day: 0), Self.item(day: -5)]
    _ = try await world.sync.enable()
    try await world.sync.includePast()

    world.source.daysMissingFromSummary = [Self.logDate(-5)]
    world.sync.recordsChanged()
    try await world.settle()

    #expect(world.calories == [200, 200])
  }

  @Test func 許可された項目が増えたら_同じ日のうちでも書き足す() async throws {
    let world = World()
    world.store.writable = [.dietaryEnergyConsumed]
    world.source.items = [Self.item(day: 0)]
    _ = try await world.sync.enable()

    world.store.writable = [.dietaryEnergyConsumed, .dietaryProtein]
    world.sync.resume()
    try await world.settle()

    #expect(world.types == [.dietaryEnergyConsumed, .dietaryProtein])
  }

  // MARK: - 途中で終わったとき

  @Test func 通信に失敗した日は_次に開いたときにそろえる() async throws {
    let world = World()
    let id = UUID()
    world.source.items = [Self.item(id: id, day: 0)]
    _ = try await world.sync.enable()

    world.source.items = []
    world.source.failure = URLError(.notConnectedToInternet)
    try? await world.change(0)
    #expect(world.calories == [200])

    world.source.failure = nil
    let reopened = world.reopened()
    reopened.sync.resume()
    try await reopened.settle()

    #expect(reopened.store.entries.isEmpty)
  }

  @Test func 過去の分の途中でサーバーが断っても_続きから重複なく書く() async throws {
    let world = World()
    let days = [0, -40, -80, -120]
    world.source.items = days.map { Self.item(day: $0) }
    _ = try await world.sync.enable()

    world.source.refusedDays = [Self.logDate(-40)]
    await #expect(throws: APIError.self) { try await world.sync.includePast() }
    #expect(world.calories == [200, 200, 200])
    #expect(world.sync.isIncomplete)

    world.source.refusedDays = []
    world.source.daysRead = []
    try await world.sync.retry()

    #expect(world.calories == [200, 200, 200, 200])
    #expect(world.source.daysRead == [Self.logDate(-40)])
    #expect(!world.sync.isIncomplete)
  }

  @Test func 何年分もの合計は_1年ずつ順に読む() async throws {
    let world = World()
    world.source.items = [Self.item(day: 0), Self.item(day: -2900)]
    _ = try await world.sync.enable()
    world.source.summaryDays = []

    try await world.sync.includePast()

    #expect(world.source.summaryDays.count == 8)
    #expect(world.source.summaryDays.allSatisfy { $0 <= 372 })
  }

  @Test func 過去の分の途中で失敗しても_次に開いたときに終わりまで書く() async throws {
    let world = World()
    world.source.items = [Self.item(day: 0), Self.item(day: -60)]
    _ = try await world.sync.enable()
    world.store.failure = HKError(.errorDatabaseInaccessible)
    await #expect(throws: HKError.self) { try await world.sync.includePast() }

    world.store.failure = nil
    let reopened = world.reopened()
    reopened.sync.resume()
    try await reopened.settle()

    #expect(reopened.calories == [200, 200])
  }

  @Test func 一度そろえた日のうちに開き直しても_すべての記録を読み直さない() async throws {
    let world = World()
    world.source.items = [Self.item(day: 0)]
    _ = try await world.sync.enable()
    let fetches = world.source.fetchCount

    let reopened = world.reopened()
    reopened.sync.resume()
    try await reopened.settle()

    #expect(world.source.fetchCount == fetches)
  }

  @Test func そろえている間に変わった日も_最後の記録に合う() async throws {
    let world = World()
    let id = UUID()
    world.source.items = [Self.item(id: id, day: 0)]
    _ = try await world.sync.enable()

    world.source.afterFetch = { [source = world.source, sync = world.sync] in
      source.afterFetch = nil
      source.items = [Self.item(id: id, day: 0, calories: 500)]
      sync.dayChanged(Self.logDate(0))
    }
    try await world.change(0)

    #expect(world.calories == [500])
  }

  // MARK: - 道具

  private static func quantities(
    _ values: [NutrientID: Double]
  ) -> [HKQuantityTypeIdentifier: HKQuantity] {
    HealthNutrition.quantities(in: NutrientAmounts(values))
  }

  private static func date(day: Int, hour: Int) -> Date {
    let calendar = Calendar.current
    let start = calendar.date(
      byAdding: .day, value: day, to: calendar.startOfDay(for: Date()))!
    return calendar.date(bySettingHour: hour, minute: 0, second: 0, of: start)!
  }

  private static func logDate(_ day: Int) -> String {
    LogItemDTO.formatLogDate(date(day: day, hour: 12))
  }

  /// 栄養が1食分の値そのままになる記録
  private static func item(
    id: UUID = UUID(), day: Int, timestamp: Date? = nil, calories: Double = 200,
    added: [NutrientID: Double] = [:]
  ) -> LogItemDTO {
    var nutrients = NutrientAmounts(
      calories: calories, protein: 10, fat: 5, netCarbs: 20, dietaryFiber: 2)
    for (id, value) in added { nutrients[id] = value }
    return LogItemDTO(
      id: id, timestamp: timestamp ?? date(day: day, hour: 12), logDate: logDate(day),
      mealType: .lunch, numberOfServings: 1, isMasterDeleted: true, foodMaster: nil,
      nutritionSnapshot: NutritionSnapshot(
        brandName: "", productName: "架空の定食", nutrients: nutrients, portionSize: 1,
        portionUnit: "食"))
  }

  private final class Account {
    var userID: String? = "user-a"
  }

  @MainActor
  private struct World {
    let store: FakeStore
    let source: FakeSource
    let defaults: UserDefaults
    let account: Account
    let sync: HealthNutritionSync

    init() {
      self.init(
        store: FakeStore(), source: FakeSource(),
        defaults: UserDefaults(suiteName: "HealthNutritionSyncTests-\(UUID().uuidString)")!,
        account: Account())
    }

    private init(
      store: FakeStore, source: FakeSource, defaults: UserDefaults, account: Account
    ) {
      self.store = store
      self.source = source
      self.defaults = defaults
      self.account = account
      sync = HealthNutritionSync(
        store: store, source: source, defaults: defaults, currentUserID: { account.userID })
    }

    /// 端末に残した状態だけを引き継いで、アプリを開き直す
    func reopened() -> World { 
      World(store: store, source: source, defaults: defaults, account: account)
    }

    func change(_ day: Int) async throws {
      sync.dayChanged(HealthNutritionSyncTests.logDate(day))
      try await settle()
    }

    func settle() async throws { try await sync.waitUntilIdle() }

    var calories: [Double] {
      store.entries.filter { $0.sample.key.type == .dietaryEnergyConsumed }
        .map { $0.sample.quantity.doubleValue(for: .kilocalorie()) }.sorted()
    }

    var types: Set<HKQuantityTypeIdentifier> { Set(store.entries.map(\.sample.key.type)) }
  }

  /// サーバーの代わり。合計は、サーバーと同じく日と食事ごとに足して返す
  private final class FakeSource: LogItemSource {
    var items: [LogItemDTO] = []
    var failure: Error?
    var fetchCount = 0
    /// 記録そのものを読んだ日
    var daysRead: [String] = []
    /// 合計に入れずに返す日。読んでいる間に記録が増減して、合計から漏れた場合に当たる
    var daysMissingFromSummary: Set<String> = []
    /// 記録を読ませない日
    var refusedDays: Set<String> = []
    /// 合計を頼まれた期間の日数
    var summaryDays: [Int] = []
    var afterFetch: (@MainActor () -> Void)?

    @MainActor
    func fetchLogItems(logDate: String) async throws -> [LogItemDTO] {
      try fetch()
      if refusedDays.contains(logDate) { throw APIError.serverError(500) }
      daysRead.append(logDate)
      let result = items.filter { $0.logDate == logDate }
      afterFetch?()
      return result
    }

    @MainActor
    func fetchDailySummary(from: String, to: String) async throws -> [DaySummaryDTO] {
      try fetch()
      summaryDays.append(RequestChunks.dateRanges(from: from, to: to, days: 1).count)
      let days = Dictionary(
        grouping: items.filter { (from...to).contains($0.logDate) }, by: \.logDate)
      return try days.filter { !daysMissingFromSummary.contains($0.key) }.map { day, items in
        let total = items.map(\.nutritionValues).reduce(.zero, +)
        var body: [String: Any] = [
          "logDate": day, "mealType": "Lunch", "itemCount": items.count,
        ]
        for id in NutrientID.allCases { body[id.rawValue] = total.amounts[id] }
        return try JSONDecoder().decode(
          DaySummaryDTO.self, from: JSONSerialization.data(withJSONObject: body))
      }
    }

    @MainActor
    func fetchFirstDay() async throws -> String? {
      try fetch()
      return items.map(\.logDate).min()
    }

    private func fetch() throws {
      fetchCount += 1
      if let failure { throw failure }
    }
  }

  /// 同じ組の値は、版が大きいときだけ置き換える。HealthKit の `HKMetadataKeySyncVersion` と同じ決まり
  private final class FakeStore: HealthNutritionStoring {
    var entries: [StoredHealthNutrition] = []
    var writable = HealthNutrition.types
    var failure: Error?
    var saveCount = 0
    var touchCount = 0

    func requestAuthorization() async throws { touchCount += 1 }

    func writableTypes() -> Set<HKQuantityTypeIdentifier> { writable }

    func stored(in interval: DateInterval) async throws -> [StoredHealthNutrition] {
      touchCount += 1
      return entries.filter { interval.contains($0.sample.date) }
    }

    func storedInterval() async throws -> DateInterval? {
      touchCount += 1
      let dates = entries.map(\.sample.date)
      guard let first = dates.min(), let last = dates.max() else { return nil }
      return DateInterval(start: first, end: last)
    }

    func apply(_ changes: HealthNutritionChanges) async throws {
      touchCount += 1
      if let failure { throw failure }
      let deleted = Set(changes.deletes.map(\.uuid))
      entries.removeAll { deleted.contains($0.uuid) }
      for (sample, version) in changes.saves {
        saveCount += 1
        if let index = entries.firstIndex(where: { $0.sample.key == sample.key }) {
          guard version > entries[index].version else { continue }
          entries.remove(at: index)
        }
        entries.append(StoredHealthNutrition(uuid: UUID(), version: version, sample: sample))
      }
    }

    func deleteAll() async throws {
      touchCount += 1
      entries = []
    }
  }
}
