import Foundation
import Testing

@testable import BiteLog

/// 合計のカードを1日ずつめくるときの、ページと日の対応。
struct DayPagerTests {
  private var calendar: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "America/New_York")!
    return calendar
  }

  private func day(_ year: Int, _ month: Int, _ day: Int, hour: Int = 0) -> Date {
    calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
  }

  @Test func 同じ日なら時刻が違っても同じページ() {
    #expect(
      DayPage.page(containing: day(2026, 12, 2, hour: 1), calendar: calendar)
        == DayPage.page(containing: day(2026, 12, 2, hour: 23), calendar: calendar))
  }

  @Test func 隣のページは隣の日() {
    let page = DayPage.page(containing: day(2026, 12, 2, hour: 9), calendar: calendar)
    #expect(DayPage.date(onPage: page - 1, calendar: calendar) == day(2026, 12, 1))
    #expect(DayPage.date(onPage: page + 1, calendar: calendar) == day(2026, 12, 3))
  }

  @Test func 月をまたいでも隣のページは隣の日() {
    let page = DayPage.page(containing: day(2026, 12, 1), calendar: calendar)
    #expect(DayPage.date(onPage: page - 1, calendar: calendar) == day(2026, 11, 30))
  }

  @Test func 夏時間が終わる日をまたいでも1日ずつ進む() {
    // 2026-11-01 に米国東部の夏時間が終わり、その日だけ25時間ある
    let page = DayPage.page(containing: day(2026, 11, 1), calendar: calendar)
    #expect(DayPage.date(onPage: page + 1, calendar: calendar) == day(2026, 11, 2))
  }

  @Test func 最後のページは今日() {
    let pages = DayPage.pages(
      selected: day(2026, 11, 28), today: day(2026, 12, 2, hour: 15), calendar: calendar)
    #expect(DayPage.date(onPage: pages.upperBound, calendar: calendar) == day(2026, 12, 2))
  }

  @Test func 暦で選んだずっと前の日もめくれる範囲に入る() {
    let selected = day(1999, 3, 4)
    let pages = DayPage.pages(selected: selected, today: day(2026, 12, 2), calendar: calendar)
    #expect(pages.contains(DayPage.page(containing: selected, calendar: calendar)))
  }
}

/// めくる先のカードに出す、日ごとの合計。
struct DayTotalsTests {
  private static func summaryRow(_ logDate: String, _ mealType: String, calories: Double) throws
    -> DaySummaryDTO
  {
    let object: [String: Any] = [
      "logDate": logDate, "mealType": mealType, "calories": calories, "protein": 0, "fat": 0,
      "netCarbs": 0, "dietaryFiber": 0, "itemCount": 1,
    ]
    return try JSONDecoder().decode(
      DaySummaryDTO.self, from: JSONSerialization.data(withJSONObject: object))
  }

  private static func item(_ logDate: String, calories: Double) -> LogItemDTO {
    let food = FoodMasterDTO(
      id: UUID(), brandName: "架空商店", productName: "試作おにぎり", calories: calories,
      dietaryFiber: 0, netCarbs: 0, fat: 0, protein: 0, portionSize: 1, portionUnit: "個",
      uniqueKey: "架空商店|試作おにぎり|個", usageCount: 1, lastNumberOfServings: 1)
    return LogItemDTO(
      id: UUID(), timestamp: Date(), logDate: logDate, mealType: .lunch, numberOfServings: 1,
      isMasterDeleted: false, foodMaster: food, nutritionSnapshot: nil)
  }

  @Test func 週の集計は食事をまたいで日ごとに足す() throws {
    let summaries = DayTotals.summaries(
      [
        try Self.summaryRow("2026-12-01", "Breakfast", calories: 300),
        try Self.summaryRow("2026-12-01", "Dinner", calories: 500),
      ],
      days: ["2026-12-01"])
    #expect(summaries["2026-12-01"]?.values.calories == 800)
  }

  @Test func 週の集計で記録の無い日は0として持つ() throws {
    let summaries = DayTotals.summaries(
      [try Self.summaryRow("2026-12-01", "Lunch", calories: 300)],
      days: ["2026-11-30", "2026-12-01"])
    #expect(summaries["2026-11-30"]?.values.calories == 0)
    #expect(summaries["2026-11-30"]?.itemCount == 0)
  }

  @Test func 記録を読んだ日は記録から出す() {
    let totals = DayTotals.totals(
      on: "2026-12-01",
      logItems: ["2026-12-01": [Self.item("2026-12-01", calories: 120)]],
      summaries: ["2026-12-01": .empty])
    #expect(totals?.values.calories == 120)
  }

  @Test func 記録を読んでいない日は週の集計から出す() throws {
    let summaries = DayTotals.summaries(
      [try Self.summaryRow("2026-12-01", "Lunch", calories: 300)], days: ["2026-12-01"])
    let totals = DayTotals.totals(
      on: "2026-12-01", logItems: ["2026-12-02": [Self.item("2026-12-02", calories: 900)]],
      summaries: summaries)
    #expect(totals?.values.calories == 300)
  }

  @Test func どちらも読んでいない日はほかの日の数字を出さない() {
    let totals = DayTotals.totals(
      on: "2026-12-01", logItems: ["2026-12-02": [Self.item("2026-12-02", calories: 900)]],
      summaries: [:])
    #expect(totals == nil)
  }
}

/// 1回払って進むページの数。
struct PageStepTests {
  @Test func 勢いよく払っても1ページまでしか進まない() {
    #expect(PageStep.limited(1_200, from: 400, width: 400) == 800)
    #expect(PageStep.limited(-400, from: 400, width: 400) == 0)
  }

  @Test func 隣のページへはそのまま進む() {
    #expect(PageStep.limited(0, from: 400, width: 400) == 0)
  }

  @Test func 払いきらなければ元のページに戻る() {
    #expect(PageStep.limited(400, from: 400, width: 400) == 400)
  }
}
