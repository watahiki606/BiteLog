import Foundation
import Testing

@testable import BiteLog

/// ヘルスケアの体組成を、BiteLog の体組成1件にまとめる規則。
/// 数値はすべて架空。
struct HealthBodyImportTests {

  private static let jst = TimeZone(identifier: "Asia/Tokyo")!
  /// 2026-01-02 07:30:00 JST
  private static let morning = Date(timeIntervalSince1970: 1_767_306_600)
  private static let inBody = "com.inbodyfitplus.appname"

  private static func sample(
    _ kind: HealthBodyKind, _ value: Double, at date: Date = morning,
    source: String = inBody
  ) -> HealthBodySample {
    HealthBodySample(kind: kind, start: date, value: value, sourceBundleID: source)
  }

  private static func measurements(
    _ samples: [HealthBodySample], accepting sources: Set<String> = HealthBodyImport.inBodySources
  ) -> [BodyMeasurementCreateDTO] {
    HealthBodyImport.measurements(from: samples, acceptedSources: sources, timeZone: jst)
  }

  @Test func InBodyのアプリが書いた値だけを取り込む() {
    let result = Self.measurements([
      Self.sample(.bodyMass, 60.0, source: "com.inbodyfitplus.appname"),
      Self.sample(.bodyMass, 61.0, at: Self.morning + 3600, source: "com.inbody.inbody2014"),
      Self.sample(.bodyMass, 70.0, at: Self.morning + 7200, source: "com.apple.Health"),
      Self.sample(.bodyMass, 71.0, at: Self.morning + 10800, source: "com.example.scale"),
    ])

    #expect(result.map(\.weightKg) == [60.0, 61.0])
  }

  @Test func 受け入れる書き手は差し替えられる() {
    let result = Self.measurements(
      [Self.sample(.bodyMass, 60.0, source: "com.example.scale")],
      accepting: ["com.example.scale"])

    #expect(result.map(\.weightKg) == [60.0])
  }

  @Test func 受け入れる書き手のサンプルが無ければ何も返さない() {
    let result = Self.measurements([Self.sample(.bodyMass, 60.0, source: "com.apple.Health")])

    #expect(result.isEmpty)
  }

  @Test func 体脂肪率は割合を百分率に直す() {
    let result = Self.measurements([
      Self.sample(.bodyFatPercentage, 0.2),
      Self.sample(.bodyFatPercentage, 0.223, at: Self.morning + 3600),
    ])

    #expect(result.map(\.bodyFatPercent) == [20.0, 22.3])
  }

  @Test func 同じ分に書かれた3つの値を1件にまとめる() throws {
    let result = Self.measurements([
      Self.sample(.bodyMass, 60.4),
      Self.sample(.bodyFatPercentage, 0.215, at: Self.morning + 2),
      Self.sample(.leanBodyMass, 47.4, at: Self.morning + 5),
    ])

    let dto = try #require(result.first)
    #expect(result.count == 1)
    #expect(dto.weightKg == 60.4)
    #expect(dto.bodyFatPercent == 21.5)
    #expect(dto.leanBodyMassKg == 47.4)
    #expect(dto.itemCount == 3)
  }

  @Test func 除脂肪量は筋肉量に入れない() throws {
    let dto = try #require(Self.measurements([Self.sample(.leanBodyMass, 47.4)]).first)

    #expect(dto.leanBodyMassKg == 47.4)
    #expect(dto.muscleMassKg == nil)
  }

  @Test func 取れた項目だけを数える() throws {
    let dto = try #require(Self.measurements([Self.sample(.bodyMass, 60.4)]).first)

    #expect(dto.itemCount == 1)
    #expect(dto.bodyFatPercent == nil)
    #expect(dto.leanBodyMassKg == nil)
  }

  @Test func 分が違えば別の件にして早い順に返す() {
    let result = Self.measurements([
      Self.sample(.bodyMass, 61.0, at: Self.morning + 3600),
      Self.sample(.bodyMass, 60.0),
    ])

    #expect(result.map(\.weightKg) == [60.0, 61.0])
  }

  @Test func 秒は切り捨てて分までを計測時刻にする() throws {
    // 07:30:00 JST は 22:30:00Z。秒が違っても同じ分なら同じ測定
    let dto = try #require(
      Self.measurements([
        Self.sample(.bodyMass, 60.0, at: Self.morning + 59)
      ]).first)

    #expect(dto.measuredAt == "2026-01-01T22:30:00.000Z")
  }

  @Test func 暦日は端末の時間帯で決める() throws {
    // UTC では前日の22:30。測った地域の暦日は翌日
    let dto = try #require(Self.measurements([Self.sample(.bodyMass, 60.0)]).first)

    #expect(dto.sourceDate == "2026-01-02")
    #expect(dto.measuredAt.hasPrefix("2026-01-01"))
  }

  @Test func 取り込んだことが分かる入力方法と測定番号を付ける() throws {
    let dto = try #require(Self.measurements([Self.sample(.bodyMass, 60.0)]).first)

    #expect(dto.inputMethod == "InBody からヘルスケア経由")
    #expect(dto.measurementIndex == 0)
  }

  @Test func 同じ分に同じ種類が複数あればあとのものを取る() throws {
    let dto = try #require(
      Self.measurements([
        Self.sample(.bodyMass, 60.0),
        Self.sample(.bodyMass, 60.2, at: Self.morning + 30),
      ]).first)

    #expect(dto.weightKg == 60.2)
  }
}
