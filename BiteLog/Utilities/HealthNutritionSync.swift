import Foundation
import HealthKit
import os

/// ヘルスケアに書く元になる、食事の記録。
protocol LogItemSource {
  func fetchLogItems(logDate: String) async throws -> [LogItemDTO]
  func fetchDailySummary(from: String, to: String) async throws -> [DaySummaryDTO]
  /// 時刻の新しい順に数えて `offset` 番目の記録の日。そこまで記録が無ければ nil
  func fetchLogDate(newestOffset offset: Int) async throws -> String?
}

extension APIClient: LogItemSource {}

extension LogItemSource {
  /// 記録のある日の、1日の合計。`firstDay` が nil なら、いちばん古い記録まで。
  ///
  /// いちばん古い記録の日を返す口はサーバーに無い。新しいほうから1年ずつ合計を読み、
  /// 読んだ件数の次の記録を尋ねて、その日へ飛ぶ。記録の無い期間が長くても、そこで止まらない
  func fetchDayTotals(since firstDay: String?) async throws -> [String: NutritionValues] {
    var totals: [String: NutritionValues] = [:]
    var itemCount = 0
    var lastDay: String?
    while let day = try await fetchLogDate(newestOffset: itemCount) {
      let to = lastDay.map { min(day, $0) } ?? day
      guard to >= firstDay ?? "", let toDate = LogItemDTO.day(fromLogDate: to),
        let yearAgo = Calendar.current.date(byAdding: .year, value: -1, to: toDate),
        let before = Calendar.current.date(byAdding: .day, value: -1, to: yearAgo)
      else { break }
      let from = max(LogItemDTO.formatLogDate(yearAgo), firstDay ?? "")
      for summary in try await fetchDailySummary(from: from, to: to) {
        totals[summary.logDate] = (totals[summary.logDate] ?? .zero) + summary.nutritionValues
        itemCount += summary.totals.itemCount
      }
      lastDay = LogItemDTO.formatLogDate(before)
    }
    return totals
  }
}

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
  private static let allSyncedKey = "healthNutritionAllSynced"
  private static let ownerKey = "healthNutritionOwner"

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

  /// 設定の画面から頼まれた仕事
  enum Work {
    case writing, deleting
  }

  /// 書く記録の範囲。nil なら書かない
  @Published private(set) var range: Range?
  /// 設定の画面から頼まれて、いましていること
  @Published private(set) var work: Work?
  /// すべての記録をそろえている間の、済んだ割合
  @Published private(set) var progress: Double?

  private let store: HealthNutritionStoring
  private let source: LogItemSource
  private let defaults: UserDefaults
  private let currentUserID: @MainActor () -> String?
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
    defaults: UserDefaults = .standard,
    currentUserID: @escaping @MainActor () -> String? = { AuthManager.shared.userId }
  ) {
    self.store = store
    self.source = source
    self.defaults = defaults
    self.currentUserID = currentUserID
    range = Range(stored: defaults.string(forKey: Self.rangeKey))
    pendingDays = Set(defaults.stringArray(forKey: Self.pendingDaysKey) ?? [])
  }

  /// いまサインインしている人が、書き込みを入れているか。
  ///
  /// 別のアカウントに替わったら書かない。そろえると、前の人の値を消して今の人の値に置き換えてしまう
  private var isActive: Bool {
    range != nil && currentUserID() == defaults.string(forKey: Self.ownerKey)
  }

  /// ヘルスケアへの書き込みが、どれか1つの項目でも許可されているか
  var isPermitted: Bool { !store.writableTypes().isEmpty }

  // MARK: - 設定の画面から

  /// 書き込みの許可を求め、今日からの記録を書き始める。どの項目も許可されなければ false。
  ///
  /// 前に書いた値がヘルスケアに残っていれば、その日から続ける。今日から始めると、
  /// 残っている値が記録を直しても変わらないまま取り残される。
  func enable() async throws -> Bool {
    work = .writing
    defer { work = nil }
    try await store.requestAuthorization()
    guard isPermitted else { return false }
    let today = LogItemDTO.formatLogDate(Date())
    let written = try await store.storedInterval().map { LogItemDTO.formatLogDate($0.start) }
    setRange(.since(min(written ?? today, today)))
    try await syncAll()
    return true
  }

  /// 過去の記録もすべて書く
  func includePast() async throws {
    work = .writing
    defer { work = nil }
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
    work = .deleting
    defer { work = nil }
    disable()
    // 書いている途中なら、止まるのを待ってから消す。先に消すと、あとから書いた値が残る
    try? await waitUntilIdle()
    try await store.deleteAll()
  }

  // MARK: - 記録の画面から

  /// `logDate` の記録が変わったかもしれない。その日をそろえる
  func dayChanged(_ logDate: String) {
    guard isActive, let range, range.contains(logDate) else { return }
    pendingDays.insert(logDate)
    startInBackground()
  }

  /// どの日の記録が変わったか分からない。食品の値を直したときや、記録をまとめて取り込んだとき
  func recordsChanged() {
    guard isActive else { return }
    requestAll()
    startInBackground()
  }

  /// アプリを開いたとき。前に終わらなかった分を続け、1日に1回はすべての記録をそろえる。
  ///
  /// Web やほかの端末で直した記録は、この端末には知らされない。1日に1回そろえれば追いつく
  func resume() {
    if range != nil, currentUserID() != nil, !isActive { disable() }
    guard isActive else { return }
    if progress == nil, defaults.string(forKey: Self.allSyncedKey) != allSyncedMark {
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
    defaults.removeObject(forKey: Self.allSyncedKey)
  }

  /// すべての記録をそろえた印。日付が変わったときと、書き込みを許可された項目が変わったときに、そろえ直す
  private var allSyncedMark: String {
    let types = store.writableTypes().map(\.rawValue).sorted().joined(separator: ",")
    return "\(LogItemDTO.formatLogDate(Date())) \(types)"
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
      while isActive {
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
        try await match([day], in: try await stored(in: period))
      }
    } catch {
      if isActive { pendingDays.insert(day) }
      throw error
    }
  }

  /// すべての記録をそろえる。
  ///
  /// 記録を全部読むとサーバーの負担が大きいので、1日の合計をヘルスケアの合計と比べ、違う日だけ読む。
  /// 1か月ずつ進めるのは、何年分もの値を一度に読むとメモリに載りきらないため
  private func runAll() async throws {
    needsAll = false
    let mark = allSyncedMark
    progress = 0
    defer { progress = nil }
    do {
      let totals = try await source.fetchDayTotals(since: range?.firstDay)
      let periods = try await self.periods(covering: Array(totals.keys))
      for (index, period) in periods.enumerated() {
        guard isActive else { return }
        let stored = try await stored(in: period)
        try await match(
          daysToMatch(totals: totals.filter { period.days.contains($0.key) }, stored: stored),
          in: stored)
        progress = Double(index + 1) / Double(periods.count)
      }
    } catch {
      if isActive { needsAll = true }
      throw error
    }
    // 書いている間にもう一度頼まれていれば、まだ終わっていない
    if isActive, !needsAll { defaults.set(mark, forKey: Self.allSyncedKey) }
  }

  /// 記録のある月と、ヘルスケアに値のある月。記録の無くなった月の値も消すために、両方を見る
  private func periods(covering logDates: [String]) async throws -> [Period] {
    var days = logDates
    if let interval = try await store.storedInterval() {
      // 記録の日は、書いたときの時間帯で決まる。今の時間帯で切った日とは前後にずれることがある
      days.append(LogItemDTO.formatLogDate(interval.start - Self.zoneMargin))
      days.append(LogItemDTO.formatLogDate(interval.end + Self.zoneMargin))
    }
    guard let first = days.min(), let last = days.max() else { return [] }
    return Period.months(from: first, to: last)
  }

  /// ヘルスケアの1日の合計が、記録の合計と違う日
  private func daysToMatch(
    totals: [String: NutritionValues], stored: [StoredHealthNutrition]
  ) -> [String] {
    let writable = store.writableTypes()
    let storedByDay = Dictionary(grouping: stored, by: \.sample.logDate)
    return Set(totals.keys).union(storedByDay.keys).sorted().filter { day in
      !HealthNutrition.isTotal(
        totals[day]?.amounts ?? NutrientAmounts(), of: storedByDay[day] ?? [], types: writable)
    }
  }

  /// BiteLog が書いた、`period` の日の値
  private func stored(in period: Period) async throws -> [StoredHealthNutrition] {
    let nearby = DateInterval(
      start: period.start - Self.zoneMargin, end: period.end + Self.zoneMargin)
    return try await store.stored(in: nearby)
      .filter { period.days.contains($0.sample.logDate) }
  }

  /// `days` の値を、今の記録と同じ中身にそろえる。
  ///
  /// 合計が違うだけでは消さない。その日の記録を読み、無くなったと確かめた値だけを消す
  private func match(_ days: [String], in stored: [StoredHealthNutrition]) async throws {
    guard let range, !days.isEmpty else { return }
    let writable = store.writableTypes()
    let items = try await fetchLogItems(on: days.filter(range.contains))
    let wanted = items.flatMap(HealthNutritionSample.samples)
      .filter { writable.contains($0.key.type) }
    // 読んでいる間に止められていたら書かない
    guard isActive else { return }
    let days = Set(days)
    try await store.apply(
      HealthNutritionChanges(
        wanted: wanted, stored: stored.filter { days.contains($0.sample.logDate) }))
  }

  /// 過去の分をまとめて書くときは何百日にもなるので、いくつか並べて読む
  private func fetchLogItems(on days: [String]) async throws -> [LogItemDTO] {
    let source = source
    return try await withThrowingTaskGroup(of: [LogItemDTO].self) { group in
      var waiting = days.makeIterator()
      for day in (0..<6).compactMap({ _ in waiting.next() }) {
        group.addTask { try await source.fetchLogItems(logDate: day) }
      }
      var items: [LogItemDTO] = []
      while let fetched = try await group.next() {
        items += fetched
        if let day = waiting.next() {
          group.addTask { try await source.fetchLogItems(logDate: day) }
        }
      }
      return items
    }
  }

  /// どの時間帯で書いた値でも、その日の値を取りこぼさない幅
  private static let zoneMargin: TimeInterval = 3 * 24 * 60 * 60

  // MARK: - 残しておく状態

  private func setRange(_ newRange: Range?) {
    range = newRange
    defaults.set(newRange?.stored, forKey: Self.rangeKey)
    defaults.set(newRange == nil ? nil : currentUserID(), forKey: Self.ownerKey)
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
