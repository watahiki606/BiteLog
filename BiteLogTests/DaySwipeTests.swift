import Foundation
import Testing

@testable import BiteLog

struct DaySwipeTests {
  private var calendar: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "America/New_York")!
    return calendar
  }

  private func day(_ year: Int, _ month: Int, _ day: Int, hour: Int = 0) -> Date {
    calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
  }

  // MARK: - 払った向き

  private let width: CGFloat = 390

  @Test func 左へ大きく払うと次の日へ移る() {
    #expect(DaySwipe.direction(translation: -200, velocity: 0, width: width) == .next)
  }

  @Test func 右へ大きく払うと前の日へ移る() {
    #expect(DaySwipe.direction(translation: 200, velocity: 0, width: width) == .previous)
  }

  @Test func 少しずらして止めただけなら移らない() {
    #expect(DaySwipe.direction(translation: -40, velocity: 0, width: width) == nil)
  }

  @Test func 短くても素早く払えば移る() {
    #expect(DaySwipe.direction(translation: 30, velocity: 900, width: width) == .previous)
  }

  @Test func 払いかけて指を戻したら移らない() {
    #expect(DaySwipe.direction(translation: -150, velocity: 800, width: width) == nil)
  }

  // MARK: - 移る先の日

  @Test func 前の日へ移る() {
    let moved = DaySwipe.destination(
      from: day(2026, 12, 2, hour: 9), direction: .previous, today: day(2026, 12, 2),
      calendar: calendar)
    #expect(moved.map { calendar.startOfDay(for: $0) } == day(2026, 12, 1))
  }

  @Test func 月をまたいで前の日へ移る() {
    let moved = DaySwipe.destination(
      from: day(2026, 12, 1), direction: .previous, today: day(2026, 12, 2), calendar: calendar)
    #expect(moved == day(2026, 11, 30))
  }

  @Test func 夏時間が終わる日をまたいでも1日ずつ移る() {
    // 2026-11-01 に米国東部の夏時間が終わり、その日だけ25時間ある
    let moved = DaySwipe.destination(
      from: day(2026, 11, 1), direction: .next, today: day(2026, 12, 2), calendar: calendar)
    #expect(moved == day(2026, 11, 2))
  }

  @Test func 昨日からは今日へ進める() {
    let moved = DaySwipe.destination(
      from: day(2026, 12, 1), direction: .next, today: day(2026, 12, 2, hour: 15),
      calendar: calendar)
    #expect(moved == day(2026, 12, 2))
  }

  @Test func 今日より先へは進まない() {
    let moved = DaySwipe.destination(
      from: day(2026, 12, 2, hour: 8), direction: .next, today: day(2026, 12, 2, hour: 15),
      calendar: calendar)
    #expect(moved == nil)
  }
}
