import Foundation
import HealthKit

/// 記録の画面が、取り込みを頼む窓口。
@MainActor
protocol HealthBodySyncing {
  /// 取り込みを入れているか
  var isEnabled: Bool { get }
  /// 取り込みを入れている人だけ、ヘルスケアの新しい体組成を取り込む。入れていなければ何もしない
  func syncIfEnabled() async
}

/// ヘルスケアの体組成を BiteLog のサーバーへ取り込む。
///
/// ヘルスケアは読み取りの許可が下りたかを教えない。許可を拒んでも空の結果が返るだけなので、
/// 取り込みを入れたかどうかは BiteLog 自身が覚える。入れていない人の端末では、ヘルスケアに触らない。
@MainActor
final class HealthBodySync: HealthBodySyncing {
  static let shared = HealthBodySync()
  static let enabledKey = "healthBodyImportEnabled"

  /// この端末でヘルスケアを使えるか。使えなければ設定の入口も出さない
  nonisolated static var isAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

  private let makeReader: () -> HealthBodyReading
  private let store: BodyMeasurementStore
  private let defaults: UserDefaults
  private let timeZone: TimeZone
  private let acceptedSources: Set<String>
  /// 取り込みの最中なら、その結果。画面が複数あっても、同じ測定を二重に送らない
  private var inFlight: Task<Int, Error>?

  init(
    makeReader: @escaping () -> HealthBodyReading = { HealthKitBodyReader() },
    store: BodyMeasurementStore = APIClient.shared,
    defaults: UserDefaults = .standard,
    timeZone: TimeZone = .current,
    acceptedSources: Set<String> = HealthBodyImport.inBodySources
  ) {
    self.makeReader = makeReader
    self.store = store
    self.defaults = defaults
    self.timeZone = timeZone
    self.acceptedSources = acceptedSources
  }

  var isEnabled: Bool { defaults.bool(forKey: Self.enabledKey) }

  /// 読み取りの許可を求め、取り込みを入れて、その場で1回取り込む。取り込んだ件数を返す。
  ///
  /// 許可の画面で何を選んでも、ここは成功する。許可が無ければ読めるものが無いだけ。
  func enable() async throws -> Int {
    try await makeReader().requestAuthorization()
    defaults.set(true, forKey: Self.enabledKey)
    return try await sync()
  }

  /// 取り込みを切る。続きの位置は残す。入れ直したときに、同じ測定をもう一度読まない
  func disable() {
    defaults.set(false, forKey: Self.enabledKey)
  }

  func syncIfEnabled() async {
    guard isEnabled else { return }
    // 取れなくても記録の画面の本題ではない。位置は進めていないので次の機会に読み直す
    _ = try? await sync()
  }

  /// 新しいサンプルを読み、1件ずつ送る。保存できた新しい件数を返す。
  ///
  /// 位置を進めるのは、すべて送れてから。途中で失敗しても、次はそこから読み直せる。
  /// 同じ計測時刻はサーバーが 409 で断るので、読み直しても二重にならない。
  func sync() async throws -> Int {
    if let inFlight { return try await inFlight.value }
    let task = Task { try await self.run() }
    inFlight = task
    defer { inFlight = nil }
    return try await task.value
  }

  private func run() async throws -> Int {
    let reader = makeReader()
    let batch = try await reader.readNewSamples()
    var saved = 0
    for dto in HealthBodyImport.measurements(
      from: batch.samples, acceptedSources: acceptedSources, timeZone: timeZone)
    {
      do {
        try await store.createBodyMeasurement(dto)
        saved += 1
      } catch APIError.conflict {
        // 既にある測定。送り終えたものとして数える
      }
    }
    reader.commit(batch.anchors)
    return saved
  }
}
