import Foundation
import Testing

@testable import BiteLog

/// 長い期間や大きな CSV を、サーバーへ分けて送るときの分け方。
struct RequestChunksTests {

  @Test func 期間は両端を含めて決まった日数ずつに分かれ最後の片は残りの日数になる() {
    let ranges = RequestChunks.dateRanges(from: "2026-01-01", to: "2026-03-05", days: 31)

    #expect(ranges.map(\.from) == ["2026-01-01", "2026-02-01", "2026-03-04"])
    #expect(ranges.map(\.to) == ["2026-01-31", "2026-03-03", "2026-03-05"])
  }

  @Test func 年をまたぐ期間もうるう日を飛ばさずに分かれる() {
    let ranges = RequestChunks.dateRanges(from: "2023-12-11", to: "2026-12-09", days: 31)

    let days = ranges.reduce(0) { sum, range in
      let from = RequestChunksTests.day(range.from), to = RequestChunksTests.day(range.to)
      return sum + Int(to.timeIntervalSince(from) / 86_400) + 1
    }
    #expect(days == 1_095)
    #expect(zip(ranges, ranges.dropFirst()).allSatisfy { previous, next in
      RequestChunksTests.day(next.from).timeIntervalSince(RequestChunksTests.day(previous.to))
        == 86_400
    })
  }

  @Test func 一日だけの期間はそのまま1つになる() {
    let ranges = RequestChunks.dateRanges(from: "2026-12-09", to: "2026-12-09", days: 31)

    #expect(ranges.map(\.from) == ["2026-12-09"])
    #expect(ranges.map(\.to) == ["2026-12-09"])
  }

  @Test func CSVは見出しを付けて決まった行数ずつに分かれ空の行は捨てる() {
    let csv = "date,meal_type\r\n2026-01-01,Lunch\n\n2026-01-02,Dinner\n  \n2026-01-03,Snack\n"

    let parts = RequestChunks.csvParts(csv, rows: 2)

    #expect(parts == [
      "date,meal_type\n2026-01-01,Lunch\n2026-01-02,Dinner",
      "date,meal_type\n2026-01-03,Snack",
    ])
  }

  @Test func データの行が無いCSVはそのまま送りサーバーに断らせる() {
    #expect(RequestChunks.csvParts("date,meal_type\n", rows: 100) == ["date,meal_type\n"])
  }

  private static func day(_ string: String) -> Date {
    let f = DateFormatter()
    f.calendar = Calendar(identifier: .gregorian)
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = TimeZone(identifier: "UTC")
    f.dateFormat = "yyyy-MM-dd"
    return f.date(from: string)!
  }
}
