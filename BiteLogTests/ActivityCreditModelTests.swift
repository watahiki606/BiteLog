import Foundation
import Testing

@testable import BiteLog

/// 消費カロリーを残りに反映する流れ。HealthKit の代わりに偽の読み取りを使う。
/// 数値はすべて架空。
@MainActor
struct ActivityCreditModelTests {

  private nonisolated static let today = Calendar.current.date(
    from: DateComponents(year: 2026, month: 1, day: 31, hour: 15))!

  private nonisolated static func day(_ daysAgo: Int) -> Date {
    let calendar = Calendar.current
    return calendar.date(byAdding: .day, value: -daysAgo, to: calendar.startOfDay(for: today))!
  }

  private static func logDate(_ daysAgo: Int) -> String {
    LogItemDTO.formatLogDate(day(daysAgo))
  }

  private final class FakeReader: ActiveEnergyReading {
    struct Unavailable: Error {}

    /// 何日前かをキーにした消費
    var burned: [Int: Double]
    var authorizationError: Error?
    var readError: Error?
    var calls = 0

    init(_ burned: [Int: Double] = [:]) { self.burned = burned }

    func requestAuthorization() async throws {
      calls += 1
      if let authorizationError { throw authorizationError }
    }

    func dailyTotals(from: Date, to: Date) async throws -> [Date: Double] {
      calls += 1
      if let readError { throw readError }
      var totals: [Date: Double] = [:]
      for (daysAgo, value) in burned {
        let day = ActivityCreditModelTests.day(daysAgo)
        if day >= Calendar.current.startOfDay(for: from) && day <= to { totals[day] = value }
      }
      return totals
    }
  }

  private nonisolated static func defaults() -> UserDefaults {
    UserDefaults(suiteName: "ActivityCreditModelTests-\(UUID().uuidString)")!
  }

  private static func model(
    _ reader: FakeReader, defaults: UserDefaults = defaults()
  ) -> ActivityCreditModel {
    ActivityCreditModel(reader: reader, defaults: defaults, now: { today })
  }

  /// 昨日まで `days` 日のあいだ毎日 `burned` だけ使った記録
  private static func steady(_ burned: Double, days: Int) -> [Int: Double] {
    Dictionary(uniqueKeysWithValues: (1...days).map { ($0, burned) })
  }

  private static func refresh(_ model: ActivityCreditModel) async {
    await model.refreshIfEnabled(from: day(7), to: day(0))
  }

  // MARK: - 足す分

  @Test func ふだんより多く使った分だけを足す() {
    #expect(ActivityCredit(burned: 570, usual: 450).added == 120)
  }

  @Test func ふだんより少ない日は目標を減らさない() {
    #expect(ActivityCredit(burned: 200, usual: 450).added == 0)
  }

  @Test func ふだんの消費がゼロなら使った分をすべて足す() {
    #expect(ActivityCredit(burned: 570, usual: 0).added == 570)
  }

  // MARK: - 入れていない人

  @Test func 入れていなければヘルスケアに触らず何も足さない() async {
    let reader = FakeReader(Self.steady(400, days: 28).merging([0: 900]) { $1 })
    let model = Self.model(reader)

    await Self.refresh(model)

    #expect(reader.calls == 0)
    #expect(model.day(on: Self.logDate(0)) == nil)
  }

  @Test func 許可の求めに失敗したら入れない() async {
    let reader = FakeReader()
    reader.authorizationError = FakeReader.Unavailable()
    let model = Self.model(reader)

    await #expect(throws: FakeReader.Unavailable.self) { try await model.enable() }

    #expect(!model.isEnabled)
  }

  @Test func 許可を拒んで何も読めなければ何も足さない() async throws {
    let model = Self.model(FakeReader())

    #expect(try await model.enable() == .nothing)
    await Self.refresh(model)

    #expect(model.day(on: Self.logDate(0)) == nil)
  }

  // MARK: - 入れた人

  @Test func 入れると直近の平均をふだんの消費にして超えた分を足す() async throws {
    // 今日の 900 は終わっていない日なので平均に入らない
    let model = Self.model(FakeReader(Self.steady(412, days: 28).merging([0: 900]) { $1 }))

    #expect(try await model.enable() == .ready)
    await Self.refresh(model)

    #expect(model.usual == 410)
    #expect(model.day(on: Self.logDate(0)) == .credit(ActivityCredit(burned: 900, usual: 410)))
    #expect(model.day(on: Self.logDate(1)) == .credit(ActivityCredit(burned: 412, usual: 410)))
  }

  @Test func 記録の無い日は足さず_記録が無いと分かる() async throws {
    let model = Self.model(FakeReader(Self.steady(400, days: 28)))
    _ = try await model.enable()
    await Self.refresh(model)

    #expect(model.day(on: Self.logDate(0)) == .noRecord)
  }

  @Test func 記録が七日に満たなければ決めず_たまったら決める() async throws {
    let reader = FakeReader(Self.steady(400, days: 6).merging([0: 900]) { $1 })
    let model = Self.model(reader)

    #expect(try await model.enable() == .tooFewDays)
    await Self.refresh(model)
    #expect(model.day(on: Self.logDate(0)) == nil)

    reader.burned[7] = 400
    await Self.refresh(model)
    #expect(model.day(on: Self.logDate(0))?.added == 500)
  }

  @Test func 自分で直したふだんの消費は次に開いても残る() async throws {
    let defaults = Self.defaults()
    let reader = FakeReader(Self.steady(400, days: 28).merging([0: 900]) { $1 })
    let model = Self.model(reader, defaults: defaults)
    _ = try await model.enable()
    model.setUsual(0)

    let reopened = Self.model(reader, defaults: defaults)
    await Self.refresh(reopened)

    #expect(reopened.isEnabled)
    #expect(reopened.day(on: Self.logDate(0))?.added == 900)
  }

  @Test func 切ると足す分が消え_入れ直すと直した値が戻る() async throws {
    let model = Self.model(FakeReader(Self.steady(400, days: 28).merging([0: 900]) { $1 }))
    _ = try await model.enable()
    model.setUsual(300)
    await Self.refresh(model)

    model.disable()
    #expect(model.day(on: Self.logDate(0)) == nil)

    _ = try await model.enable()
    await Self.refresh(model)
    #expect(model.day(on: Self.logDate(0))?.added == 600)
  }

  @Test func ヘルスケアで消えた日の分は読み直すと消える() async throws {
    let reader = FakeReader(Self.steady(400, days: 28).merging([0: 900]) { $1 })
    let model = Self.model(reader)
    _ = try await model.enable()
    await Self.refresh(model)

    reader.burned[0] = nil
    await Self.refresh(model)

    #expect(model.day(on: Self.logDate(0)) == .noRecord)
  }

  @Test func 読めなかったときは前に読んだ分を残す() async throws {
    let reader = FakeReader(Self.steady(400, days: 28).merging([0: 900]) { $1 })
    let model = Self.model(reader)
    _ = try await model.enable()
    await Self.refresh(model)

    reader.readError = FakeReader.Unavailable()
    await Self.refresh(model)

    #expect(model.day(on: Self.logDate(0))?.added == 500)
  }
}
