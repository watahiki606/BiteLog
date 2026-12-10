import Combine
import Foundation

/// 記録の画面に置く体組成カードの状態。
///
/// 測定はヘルスケアからの取り込みと、すでにサーバーにある記録から来る。
/// 画面を開いたときに取り込みを済ませてから、見ている日の前後を読み直す。
@MainActor
final class BodyCompositionModel: ObservableObject {
  /// カードに出すもの。見ている日の測定と、1件を開いたときに比べる相手を探す範囲
  @Published private(set) var summary: BodyCardSummary.Summary?
  /// 測定を消せなかったときの伝え方。消えたように見えて消えていない状態を残さない
  @Published var deleteFailure: OperationFailure?

  private let api: BodyMeasurementStore
  private let healthSync: HealthBodySyncing
  private let timeZone: TimeZone
  private let calendar: Calendar
  private var day: String?

  init(
    api: BodyMeasurementStore = APIClient.shared,
    healthSync: HealthBodySyncing = HealthBodySync.shared,
    timeZone: TimeZone = .current
  ) {
    self.api = api
    self.healthSync = healthSync
    self.timeZone = timeZone
    var calendar = Calendar.current
    calendar.timeZone = timeZone
    self.calendar = calendar
  }

  /// カードを出すか。
  ///
  /// 体組成を持っている人には、見ている日に測っていなくても出す。前回の値を出せる。
  /// 持っていなくても、ヘルスケアの取り込みを入れた人には出す。測ればここに載ると伝えられる。
  var isVisible: Bool { (summary?.hasAnyData ?? false) || healthSync.isEnabled }

  /// 読み終えて、範囲に測定が1件も無いか。カードの中身が空のとき、何を待てばよいかを出す
  var isEmpty: Bool { summary.map { !$0.hasAnyData } ?? false }

  /// 見ている日が変わったときや、アプリに戻ったときに呼ぶ。
  func load(date: Date) async {
    let day = BodyMeasurementDTO.formatDay(date, timeZone: timeZone)
    self.day = day
    // 取り込んだぶんを、続く取り直しで拾えるように先に済ませる
    await healthSync.syncIfEnabled()
    await reload(day: day)
  }

  /// 1件を開いたときに比べる相手。前の日の同じ頃に測った回
  func reference(for measurement: BodyMeasurementDTO) -> BodyMeasurementDTO? {
    BodyMeasurementDetail.reference(
      for: measurement, among: summary?.recent ?? [], calendar: calendar)
  }

  /// 測定1件を消す。取り込みをやり直したいときや、他人が乗ったぶんが混ざったとき。
  ///
  /// 失敗したら画面に伝えて、行はサーバーの中身で引き直す。
  func delete(_ measurement: BodyMeasurementDTO) async {
    do {
      try await api.deleteBodyMeasurement(id: measurement.id)
    } catch {
      deleteFailure = .deleting(error)
    }
    if let day { await reload(day: day) }
  }

  /// 見ている日を末尾にした直近の範囲を取る。
  ///
  /// その日の1件だけでは足りない。前の日の同じ頃との差と、測っていない日に出す
  /// 「前回は何日前か」のために少し遡る。
  private func reload(day: String) async {
    let from = BodyCardSummary.offsetDay(
      day, by: -(BodyCardSummary.lookbackDays - 1), calendar: calendar)
    do {
      let measurements = try await api.fetchBodyMeasurements(from: from, to: day)
      summary = BodyCardSummary.make(measurements, day: day, calendar: calendar)
    } catch {
      // 取れなくてもカードが消えるだけ。記録の画面の本題ではないので何も言わない
    }
  }
}

/// 測定の出し入れ。実物は `APIClient` で、差し替えられるように切っている。
protocol BodyMeasurementStore {
  func fetchBodyMeasurements(from: String, to: String) async throws -> [BodyMeasurementDTO]
  func createBodyMeasurement(_ dto: BodyMeasurementCreateDTO) async throws
  func deleteBodyMeasurement(id: String) async throws
}

extension APIClient: BodyMeasurementStore {}
