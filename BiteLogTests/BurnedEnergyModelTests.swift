import Foundation
import Testing

@testable import BiteLog

/// ヘルスケアの消費カロリーを記録の画面に出す流れ。HealthKit の代わりに偽の読み取りを使う。
/// 数値はすべて架空。
@MainActor
struct BurnedEnergyModelTests {

  private nonisolated static func day(_ daysAgo: Int) -> Date {
    let calendar = Calendar.current
    return calendar.date(byAdding: .day, value: -daysAgo, to: calendar.startOfDay(for: Date()))!
  }

  private static func burned(_ model: BurnedEnergyModel, daysAgo: Int) -> BurnedEnergy? {
    model.burned(on: LogItemDTO.formatLogDate(day(daysAgo)))
  }

  private final class FakeReader: BurnedEnergyReading {
    struct Unavailable: Error {}

    /// 何日前かをキーにした消費
    var resting: [Int: Double]
    var active: [Int: Double]
    var authorizationError: Error?
    var readError: Error?
    var calls = 0
    /// 読む直前に1回だけ走らせる割り込み
    var beforeNextRead: (() async -> Void)?

    init(resting: [Int: Double] = [:], active: [Int: Double] = [:]) {
      self.resting = resting
      self.active = active
    }

    func requestAuthorization() async throws {
      calls += 1
      if let authorizationError { throw authorizationError }
    }

    func dailyTotals(of part: BurnedEnergyPart, from: Date, to: Date) async throws -> [Date: Double] {
      calls += 1
      if let readError { throw readError }
      let source = part == .resting ? resting : active
      var totals: [Date: Double] = [:]
      for (daysAgo, value) in source {
        let day = BurnedEnergyModelTests.day(daysAgo)
        if day >= Calendar.current.startOfDay(for: from) && day <= to { totals[day] = value }
      }
      if let interrupt = beforeNextRead {
        beforeNextRead = nil
        await interrupt()
      }
      return totals
    }
  }

  private nonisolated static func defaults() -> UserDefaults {
    UserDefaults(suiteName: "BurnedEnergyModelTests-\(UUID().uuidString)")!
  }

  private static func refresh(_ model: BurnedEnergyModel) async {
    await model.refreshIfEnabled(from: day(7), to: day(0))
  }

  private static func enabledModel(_ reader: FakeReader) async throws -> BurnedEnergyModel {
    let model = BurnedEnergyModel(reader: reader, defaults: defaults())
    _ = try await model.enable()
    await refresh(model)
    return model
  }

  // MARK: - 入れていない人

  @Test func 入れていなければヘルスケアに触らず消費を出さない() async {
    let reader = FakeReader(resting: [0: 1500], active: [0: 600])
    let model = BurnedEnergyModel(reader: reader, defaults: Self.defaults())

    await Self.refresh(model)

    #expect(reader.calls == 0)
    #expect(Self.burned(model, daysAgo: 0) == nil)
  }

  @Test func 許可の求めに失敗したら入れない() async {
    let reader = FakeReader()
    reader.authorizationError = FakeReader.Unavailable()
    let model = BurnedEnergyModel(reader: reader, defaults: Self.defaults())

    await #expect(throws: FakeReader.Unavailable.self) { try await model.enable() }

    #expect(!model.isEnabled)
  }

  @Test func 許可を拒んで何も読めなければ見つからないと返し消費を出さない() async throws {
    let model = BurnedEnergyModel(reader: FakeReader(), defaults: Self.defaults())

    #expect(try await model.enable() == false)
    await Self.refresh(model)

    #expect(Self.burned(model, daysAgo: 0) == nil)
  }

  // MARK: - 入れた人

  @Test func 安静時とアクティブを別々に持つ() async throws {
    let model = try await Self.enabledModel(
      FakeReader(resting: [0: 800, 1: 1550], active: [0: 120, 1: 640]))

    #expect(Self.burned(model, daysAgo: 0) == BurnedEnergy(resting: 800, active: 120))
    #expect(Self.burned(model, daysAgo: 1) == BurnedEnergy(resting: 1550, active: 640))
  }

  @Test func 片方しか記録の無い日は消費を出さない() async throws {
    let model = try await Self.enabledModel(
      FakeReader(resting: [0: 800, 1: 1550], active: [1: 640, 2: 500]))

    #expect(Self.burned(model, daysAgo: 0) == nil)
    #expect(Self.burned(model, daysAgo: 1)?.total == 2190)
    #expect(Self.burned(model, daysAgo: 2) == nil)
  }

  @Test func 次に開いても入れたままになる() async throws {
    let defaults = Self.defaults()
    let reader = FakeReader(resting: [0: 800], active: [0: 120])
    #expect(try await BurnedEnergyModel(reader: reader, defaults: defaults).enable())

    let reopened = BurnedEnergyModel(reader: reader, defaults: defaults)
    await Self.refresh(reopened)

    #expect(Self.burned(reopened, daysAgo: 0)?.total == 920)
  }

  @Test func 切ると消費が消える() async throws {
    let model = try await Self.enabledModel(FakeReader(resting: [0: 800], active: [0: 120]))

    model.disable()
    await Self.refresh(model)

    #expect(Self.burned(model, daysAgo: 0) == nil)
  }

  @Test func ヘルスケアで消えた日は読み直すと消える() async throws {
    let reader = FakeReader(resting: [0: 800], active: [0: 120])
    let model = try await Self.enabledModel(reader)

    reader.resting = [:]
    reader.active = [:]
    await Self.refresh(model)

    #expect(Self.burned(model, daysAgo: 0) == nil)
  }

  @Test func 読めなかったときは前に読んだ値を残す() async throws {
    let reader = FakeReader(resting: [0: 800], active: [0: 120])
    let model = try await Self.enabledModel(reader)

    reader.readError = FakeReader.Unavailable()
    await Self.refresh(model)

    #expect(Self.burned(model, daysAgo: 0)?.total == 920)
  }

  @Test func 先に始めた読み込みが後から終わっても新しい値を上書きしない() async throws {
    let reader = FakeReader(resting: [0: 800], active: [0: 120])
    let model = try await Self.enabledModel(reader)

    reader.beforeNextRead = {
      reader.resting = [0: 900]
      await Self.refresh(model)
      reader.resting = [0: 800]
    }
    await Self.refresh(model)

    #expect(Self.burned(model, daysAgo: 0)?.total == 1020)
  }

  // MARK: - 画面に並ぶ数字

  @Test func 消費は画面に出ている基礎代謝と活動の足し算に合う() {
    // 丸める前の合計は 2100.8 だが、画面の 1530 と 570 の合計は 2100
    #expect(BurnedEnergy(resting: 1530.4, active: 570.4).total == 2100)
  }

  @Test func 差は画面に出ている摂取と消費の引き算に合う() {
    // 丸める前の差は -457.2 だが、画面の 1642 と 2100 の差は -458
    let burned = BurnedEnergy(resting: 1530, active: 569.6)
    #expect(CalorieBalance(intake: 1642.4, burned: burned).differenceText.contains("−458"))
    #expect(CalorieBalance(intake: 2500, burned: burned).differenceText.contains("+400"))
    #expect(
      CalorieBalance(intake: 2100, burned: burned).differenceText
        == NSLocalizedString("Calories.SameAsBurned", comment: ""))
  }
}
