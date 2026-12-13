import Foundation

/// 消費カロリーを残りに反映するかの設定と、日ごとの消費。記録の画面と設定の画面が同じものを見る。
///
/// 読んだ消費は端末の外へ出さず、保存もしない。ヘルスケアが正本なので、表示のたびに読めば足りる。
/// 端末に覚えるのは、反映を入れたかと、ふだんの消費だけ。
///
/// ヘルスケアは読み取りの許可が下りたかを教えない。入れたかどうかは BiteLog が覚え、
/// 入れていない人の端末ではヘルスケアに触らない。
@MainActor
final class ActivityCreditModel: ObservableObject {
  static let shared = ActivityCreditModel()
  static let enabledKey = "activityCreditEnabled"
  static let usualKey = "activityCreditUsualKcal"

  @Published private(set) var isEnabled: Bool
  /// 目標に入っているとみなす、ふだんの1日の消費。まだ決まっていなければ nil で、何も足さない
  @Published private(set) var usual: Double?
  @Published private var burnedByDate: [String: Double] = [:]

  private let reader: ActiveEnergyReading
  private let defaults: UserDefaults
  private let now: () -> Date

  /// 反映を入れたときに読めたもの
  enum Reading: Equatable {
    case ready
    /// 読めたが、ふだんの消費を決めるには日数が足りない
    case tooFewDays
    /// 1日も読めない。許可が無いのか、記録が無いのかは区別できない
    case nothing
  }

  init(
    reader: ActiveEnergyReading = HealthKitActiveEnergyReader(),
    defaults: UserDefaults = .standard,
    now: @escaping () -> Date = Date.init
  ) {
    self.reader = reader
    self.defaults = defaults
    self.now = now
    isEnabled = defaults.bool(forKey: Self.enabledKey)
    usual = defaults.object(forKey: Self.usualKey) as? Double
  }

  /// その日の消費と足す分。出すものが無ければ nil。
  ///
  /// 入れていない、ふだんの消費が決まっていない、1日も読めていない、のどれかならどの日も nil になる。
  /// 許可していない人の画面を、入れる前と変えないため。
  func day(on logDate: String) -> ActivityDay? {
    guard isEnabled, let usual, !burnedByDate.isEmpty else { return nil }
    guard let burned = burnedByDate[logDate] else { return .noRecord }
    return .credit(ActivityCredit(burned: burned, usual: usual))
  }

  /// 読み取りの許可を求め、反映を入れる。許可の画面で何を選んでも成功する
  func enable() async throws -> Reading {
    try await reader.requestAuthorization()
    let totals = try await recentTotals()
    isEnabled = true
    defaults.set(true, forKey: Self.enabledKey)
    if usual == nil { setUsual(average(of: totals)) }
    if totals.isEmpty { return .nothing }
    return usual == nil ? .tooFewDays : .ready
  }

  /// ふだんの消費は残す。入れ直したときに、自分で直した値が消えない
  func disable() {
    isEnabled = false
    defaults.set(false, forKey: Self.enabledKey)
    burnedByDate = [:]
  }

  func setUsual(_ value: Double?) {
    usual = value
    defaults.set(value, forKey: Self.usualKey)
  }

  /// 直近の平均でふだんの消費を決め直す。日数が足りなければ今の値を変えず、false を返す
  func resetUsualToRecentAverage() async throws -> Bool {
    guard let average = average(of: try await recentTotals()) else { return false }
    setUsual(average)
    return true
  }

  /// `from` の日から `to` の日までの消費を読み直す。入れていなければ何もしない。
  ///
  /// 読めなくても伝えない。記録の画面の本題ではなく、足す分が古いままか、出ないだけ。
  func refreshIfEnabled(from: Date, to: Date) async {
    guard isEnabled else { return }
    if usual == nil, let recent = try? await recentTotals(), isEnabled, usual == nil {
      setUsual(average(of: recent))
    }
    guard let totals = try? await reader.dailyTotals(from: from, to: to), isEnabled else { return }
    let first = LogItemDTO.formatLogDate(from)
    let last = LogItemDTO.formatLogDate(to)
    // ヘルスケアで消された日の値を残さないよう、読んだ範囲はまるごと入れ替える
    var updated = burnedByDate.filter { $0.key < first || $0.key > last }
    for (day, burned) in totals { updated[LogItemDTO.formatLogDate(day)] = burned }
    burnedByDate = updated
  }

  // MARK: - 内側

  /// 今日を含む直近の、日ごとの消費
  private func recentTotals() async throws -> [Date: Double] {
    let today = Calendar.current.startOfDay(for: now())
    let from =
      Calendar.current.date(byAdding: .day, value: -UsualActivity.lookbackDays, to: today) ?? today
    return try await reader.dailyTotals(from: from, to: today)
  }

  /// まだ終わっていない今日は平均に入れない
  private func average(of totals: [Date: Double]) -> Double? {
    let today = Calendar.current.startOfDay(for: now())
    return UsualActivity.average(of: totals.filter { $0.key < today }.map(\.value))
  }
}
