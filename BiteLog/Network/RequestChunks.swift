import Foundation

/// サーバーへ送る期間や CSV を、1回のリクエストで扱う量に分ける。
///
/// Worker の無料プランは、1回のリクエストの CPU 時間が10ms まで。
/// サーバーの CPU 時間は、返す行数や受け取る行数にほぼ比例して増える。
/// 1回あたりの量は、立ち上がった直後の Worker でも10ms に収まる大きさを
/// cloudflare/bench/cpu.mjs で測って決めた。
enum RequestChunks {
  /// 栄養の日ごと・食事ごとの合計。1日に最大5行
  static let summaryDays = 31
  /// 体組成の計測。1日に何度も乗る
  static let bodyMeasurementDays = 90
  /// 記録の CSV の行数
  static let logCSVRows = 100

  private static let formatter: DateFormatter = {
    let f = DateFormatter()
    f.calendar = Calendar(identifier: .gregorian)
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = TimeZone(identifier: "UTC")
    f.dateFormat = "yyyy-MM-dd"
    return f
  }()

  /// "yyyy-MM-dd" の期間 [from, to] を、両端を含めて days 日ずつに分ける。古い順に並ぶ。
  /// 日付として読めないときは分けずに返し、サーバーの判定に任せる
  static func dateRanges(from: String, to: String, days: Int) -> [(from: String, to: String)] {
    guard let start = formatter.date(from: from), let end = formatter.date(from: to), start <= end
    else { return [(from, to)] }
    let calendar = formatter.calendar!
    var ranges: [(from: String, to: String)] = []
    var chunkStart = start
    while chunkStart <= end {
      let chunkEnd = min(calendar.date(byAdding: .day, value: days - 1, to: chunkStart)!, end)
      ranges.append((formatter.string(from: chunkStart), formatter.string(from: chunkEnd)))
      chunkStart = calendar.date(byAdding: .day, value: 1, to: chunkEnd)!
    }
    return ranges
  }

  /// CSV を、見出しの行を付けた rows 行ずつの CSV に分ける。
  /// サーバーも改行で行に分けて空の行を捨てるので、同じ区切り方にする
  static func csvParts(_ text: String, rows: Int) -> [String] {
    let lines = text.split(whereSeparator: \.isNewline).filter {
      !$0.trimmingCharacters(in: .whitespaces).isEmpty
    }
    guard let header = lines.first, lines.count > 1 else { return [text] }
    return stride(from: 1, to: lines.count, by: rows).map { start in
      ([header] + lines[start..<min(start + rows, lines.count)]).joined(separator: "\n")
    }
  }
}
