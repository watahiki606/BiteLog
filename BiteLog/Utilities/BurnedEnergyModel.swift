import Foundation

/// 消費カロリーを記録の画面に出すかの設定と、日ごとの消費。記録の画面と設定の画面が同じものを見る。
///
/// 読んだ消費は端末の外へ出さず、保存もしない。ヘルスケアが正本なので、表示のたびに読めば足りる。
///
/// ヘルスケアは読み取りの許可が下りたかを教えない。入れたかどうかは BiteLog が覚え、
/// 入れていない人の端末ではヘルスケアに触らない。
@MainActor
final class BurnedEnergyModel: ObservableObject {
  static let shared = BurnedEnergyModel()
  static let enabledKey = "healthBurnedEnergyEnabled"

  @Published private(set) var isEnabled: Bool
  /// 最後に読んだ範囲の、日ごとの消費
  @Published private var burnedByDate: [String: BurnedEnergy] = [:]

  private let reader: BurnedEnergyReading
  private let defaults: UserDefaults
  /// 最後に始めた読み込みの番号。先に始めた読み込みが後から終わっても、新しい結果を上書きさせない
  private var latestRefresh = 0

  init(
    reader: BurnedEnergyReading = HealthKitBurnedEnergyReader(),
    defaults: UserDefaults = .standard
  ) {
    self.reader = reader
    self.defaults = defaults
    isEnabled = defaults.bool(forKey: Self.enabledKey)
  }

  /// その日に消費したカロリー。入れていないか、その日の記録が無ければ nil
  func burned(on logDate: String) -> BurnedEnergy? {
    burnedByDate[logDate]
  }

  /// 最後に読んだ範囲に、消費を出せる日が1日でもあるか
  var hasRecords: Bool { !burnedByDate.isEmpty }

  /// 読み取りの許可を求め、表示を入れる。直近の1週間に読める日が1日でもあれば true。
  ///
  /// 許可の画面で何を選んでも成功する。読めないのが、許可が無いからか記録が無いからかは区別できない。
  func enable() async throws -> Bool {
    try await reader.requestAuthorization()
    let today = Date()
    let weekAgo = Calendar.current.date(byAdding: .day, value: -7, to: today) ?? today
    let recent = try await dailyTotals(from: weekAgo, to: today)
    isEnabled = true
    defaults.set(true, forKey: Self.enabledKey)
    return !recent.isEmpty
  }

  func disable() {
    isEnabled = false
    defaults.set(false, forKey: Self.enabledKey)
    burnedByDate = [:]
  }

  /// `from` の日から `to` の日までの消費を読み直す。入れていなければ何もしない。
  ///
  /// 読めなくても伝えない。記録の画面の本題ではなく、前に読んだ値が残るだけ。
  func refreshIfEnabled(from: Date, to: Date) async {
    guard isEnabled else { return }
    latestRefresh += 1
    let refresh = latestRefresh
    guard let totals = try? await dailyTotals(from: from, to: to),
      isEnabled, refresh == latestRefresh
    else { return }
    burnedByDate = totals
  }

  /// 安静時とアクティブの両方がある日の消費。
  ///
  /// 片方しか無い日は入れない。片方だけの値を消費として出すと、実際より大幅に少なく見える。
  private func dailyTotals(from: Date, to: Date) async throws -> [String: BurnedEnergy] {
    let resting = try await reader.dailyTotals(of: .resting, from: from, to: to)
    let active = try await reader.dailyTotals(of: .active, from: from, to: to)
    var totals: [String: BurnedEnergy] = [:]
    for (day, restingEnergy) in resting {
      guard let activeEnergy = active[day] else { continue }
      totals[LogItemDTO.formatLogDate(day)] = BurnedEnergy(
        resting: restingEnergy, active: activeEnergy)
    }
    return totals
  }
}
