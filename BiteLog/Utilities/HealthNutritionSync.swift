import Foundation
import HealthKit
import os

/// ヘルスケアに書く元になる、食事の記録。
protocol LogItemSource {
  func fetchLogItems(logDate: String) async throws -> [LogItemDTO]
  /// `logDate` 以降の記録。nil ならすべて
  func fetchLogItems(since logDate: String?) async throws -> [LogItemDTO]
}

extension APIClient: LogItemSource {}

/// 食事の記録の栄養を、ヘルスケアに書く。記録の画面と設定の画面が同じものを見る。
///
/// 記録が足された、直された、消されたという出来事をそのまま写すのではなく、ヘルスケアにある
/// BiteLog の値を、サーバーにある今の記録と同じ中身にそろえる。途中で落ちても、同じ日を何度そろえても、
/// 二重にならない。食品の値を直して過去の記録が変わったときも、Web で直したときも同じ流れで追いつく。
@MainActor
final class HealthNutritionSync: ObservableObject {
  static let shared = HealthNutritionSync()
  static let rangeKey = "healthNutritionRange"
  private static let pendingDaysKey = "healthNutritionPendingDays"
  private static let allSyncedOnKey = "healthNutritionAllSyncedOn"

  /// どの記録を書くか
  enum Range: Equatable {
    /// この日からの記録
    case since(String)
    case all

    fileprivate init?(stored: String?) {
      switch stored {
      case nil: return nil
      case "all": self = .all
      case let day?: self = .since(day)
      }
    }

    fileprivate var stored: String {
      switch self {
      case .since(let day): return day
      case .all: return "all"
      }
    }

    fileprivate var firstDay: String? {
      switch self {
      case .since(let day): return day
      case .all: return nil
      }
    }

    fileprivate func contains(_ logDate: String) -> Bool {
      firstDay.map { logDate >= $0 } ?? true
    }
  }

  /// 書く記録の範囲。nil なら書かない
  @Published private(set) var range: Range?
  /// 設定の画面から頼まれた仕事の最中か
  @Published private(set) var isWorking = false
  /// すべての記録をそろえている間の、済んだ割合
  @Published private(set) var progress: Double?

  private let store: HealthNutritionStoring
  private let source: LogItemSource
  private let defaults: UserDefaults
  private let logger = Logger(subsystem: "com.watahiki.BiteLog", category: "HealthNutrition")

  /// まだそろえていない日。途中でアプリが終わっても次に続けられるよう、端末に残す
  private var pendingDays: Set<String> { didSet { savePendingDays() } }
  private var dayInProgress: String? { didSet { savePendingDays() } }
  /// すべての記録をそろえ直す必要があるか
  private var needsAll = false
  private var worker: Task<Void, Error>?

  init(
    store: HealthNutritionStoring = HealthKitNutritionStore(),
    source: LogItemSource = APIClient.shared,
    defaults: UserDefaults = .standard
  ) {
    self.store = store
    self.source = source
    self.defaults = defaults
    range = Range(stored: defaults.string(forKey: Self.rangeKey))
    pendingDays = Set(defaults.stringArray(forKey: Self.pendingDaysKey) ?? [])
  }

  // MARK: - 設定の画面から

  /// 書き込みの許可を求め、今日からの記録を書き始める。どの項目も許可されなければ false。
  ///
  /// 前に書いた値がヘルスケアに残っていれば、その日から続ける。今日から始めると、
  /// 残っている値が記録を直しても変わらないまま取り残される。
  func enable() async throws -> Bool {
    isWorking = true
    defer { isWorking = false }
    try await store.requestAuthorization()
    guard !store.writableTypes().isEmpty else { return false }
    let today = LogItemDTO.formatLogDate(Date())
    let written = try await store.storedInterval().map { LogItemDTO.formatLogDate($0.start) }
    setRange(.since(min(written ?? today, today)))
    try await syncAll()
    return true
  }

  /// 過去の記録もすべて書く
  func includePast() async throws {
    isWorking = true
    defer { isWorking = false }
    setRange(.all)
    try await syncAll()
  }

  /// 書き込みを止める。書いた値はヘルスケアに残る
  func disable() {
    setRange(nil)
    pendingDays = []
    needsAll = false
  }

  /// 書き込みを止めて、書いた値をヘルスケアから消す
  func disableAndDelete() async throws {
    isWorking = true
    defer { isWorking = false }
    disable()
    // 書いている途中なら、止まるのを待ってから消す。先に消すと、あとから書いた値が残る
    try? await waitUntilIdle()
    try await store.deleteAll()
  }

  // MARK: - 記録の画面から

  /// `logDate` の記録が変わったかもしれない。その日をそろえる
  func dayChanged(_ logDate: String) {
    guard let range, range.contains(logDate) else { return }
    pendingDays.insert(logDate)
    startInBackground()
  }

  /// どの日の記録が変わったか分からない。食品の値を直したときや、記録をまとめて取り込んだとき
  func recordsChanged() {
    guard range != nil else { return }
    requestAll()
    startInBackground()
  }

  /// アプリを開いたとき。前に終わらなかった分を続け、1日に1回はすべての記録をそろえる。
  ///
  /// Web やほかの端末で直した記録は、この端末には知らされない。1日に1回そろえれば追いつく
  func resume() {
    guard range != nil else { return }
    if defaults.string(forKey: Self.allSyncedOnKey) != LogItemDTO.formatLogDate(Date()) {
      requestAll()
    }
    startInBackground()
  }

  /// 動いている書き込みが終わるまで待つ
  func waitUntilIdle() async throws {
    try await worker?.value
  }

  // MARK: - 順番にそろえる

  private func syncAll() async throws {
    requestAll()
    try await start().value
  }

  private func requestAll() {
    needsAll = true
    defaults.removeObject(forKey: Self.allSyncedOnKey)
  }

  private func startInBackground() {
    let task = start()
    Task {
      do {
        try await task.value
      } catch {
        // 食事を記録する操作の本題ではないので画面には出さない。終わらなかった日は残してあり、次に続ける
        logger.error("ヘルスケアに書けなかった: \(error.localizedDescription, privacy: .public)")
      }
    }
  }

  /// 書くのは同時に1つだけ。動いていれば、そこに任せる
  private func start() -> Task<Void, Error> {
    if let worker { return worker }
    let task = Task {
      defer { worker = nil }
      while range != nil {
        if needsAll {
          try await runAll()
        } else if let day = pendingDays.first {
          try await run(day)
        } else {
          return
        }
      }
    }
    worker = task
    return task
  }

  private func run(_ day: String) async throws {
    dayInProgress = day
    pendingDays.remove(day)
    defer { dayInProgress = nil }
    do {
      if let period = Period(day: day) {
        try await match(try await source.fetchLogItems(logDate: day), in: period)
      }
    } catch {
      if range != nil { pendingDays.insert(day) }
      throw error
    }
  }

  /// 1か月ずつそろえる。何年分もの値を一度に読むと、メモリに載りきらない
  private func runAll() async throws {
    needsAll = false
    progress = 0
    defer { progress = nil }
    do {
      let items = try await source.fetchLogItems(since: range?.firstDay)
      let periods = try await self.periods(covering: items)
      for (index, period) in periods.enumerated() {
        guard range != nil else { return }
        try await match(items.filter { period.days.contains($0.logDate) }, in: period)
        progress = Double(index + 1) / Double(periods.count)
      }
    } catch {
      if range != nil { needsAll = true }
      throw error
    }
    // 書いている間にもう一度頼まれていれば、まだ終わっていない
    if range != nil, !needsAll {
      defaults.set(LogItemDTO.formatLogDate(Date()), forKey: Self.allSyncedOnKey)
    }
  }

  /// 記録のある月と、ヘルスケアに値のある月。記録の無くなった月の値も消すために、両方を見る
  private func periods(covering items: [LogItemDTO]) async throws -> [Period] {
    var days = items.map(\.logDate)
    if let interval = try await store.storedInterval() {
      // 記録の日は、書いたときの時間帯で決まる。今の時間帯で切った日とは前後にずれることがある
      days.append(LogItemDTO.formatLogDate(interval.start - Self.zoneMargin))
      days.append(LogItemDTO.formatLogDate(interval.end + Self.zoneMargin))
    }
    guard let first = days.min(), let last = days.max() else { return [] }
    return Period.months(from: first, to: last)
  }

  /// `period` の日の値を、`items` と同じ中身にそろえる
  private func match(_ items: [LogItemDTO], in period: Period) async throws {
    guard let range else { return }
    let writable = store.writableTypes()
    let wanted = items.filter { range.contains($0.logDate) }
      .flatMap(HealthNutritionSample.samples)
      .filter { writable.contains($0.key.type) }
    let nearby = DateInterval(
      start: period.start - Self.zoneMargin, end: period.end + Self.zoneMargin)
    let stored = try await store.stored(in: nearby)
      .filter { period.days.contains($0.sample.logDate) }
    // 読んでいる間に止められていたら書かない
    guard self.range != nil else { return }
    try await store.apply(HealthNutritionChanges(wanted: wanted, stored: stored))
  }

  /// どの時間帯で書いた値でも、その日の値を取りこぼさない幅
  private static let zoneMargin: TimeInterval = 3 * 24 * 60 * 60

  // MARK: - 残しておく状態

  private func setRange(_ newRange: Range?) {
    range = newRange
    defaults.set(newRange?.stored, forKey: Self.rangeKey)
  }

  private func savePendingDays() {
    defaults.set(
      Array(pendingDays.union([dayInProgress].compactMap { $0 })), forKey: Self.pendingDaysKey)
  }
}

/// 一度にそろえる日の範囲
private struct Period {
  let days: ClosedRange<String>
  let start: Date
  let end: Date

  init?(day: String) {
    guard let start = LogItemDTO.day(fromLogDate: day),
      let end = Calendar.current.date(byAdding: .day, value: 1, to: start)
    else { return nil }
    self.days = day...day
    self.start = start
    self.end = end
  }

  private init?(monthStarting start: Date) {
    guard let end = Calendar.current.date(byAdding: .month, value: 1, to: start),
      let lastDay = Calendar.current.date(byAdding: .day, value: -1, to: end)
    else { return nil }
    self.days = LogItemDTO.formatLogDate(start)...LogItemDTO.formatLogDate(lastDay)
    self.start = start
    self.end = end
  }

  /// `first` の日の月から `last` の日の月まで、ひと月ずつ
  static func months(from first: String, to last: String) -> [Period] {
    guard let firstDay = LogItemDTO.day(fromLogDate: first),
      let lastDay = LogItemDTO.day(fromLogDate: last),
      var start = Calendar.current.dateInterval(of: .month, for: firstDay)?.start
    else { return [] }
    var periods: [Period] = []
    while start <= lastDay, let period = Period(monthStarting: start) {
      periods.append(period)
      start = period.end
    }
    return periods
  }
}
