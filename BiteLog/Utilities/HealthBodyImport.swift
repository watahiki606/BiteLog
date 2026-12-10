import Foundation

/// ヘルスケアから読む体組成の種類。
enum HealthBodyKind: CaseIterable, Hashable {
  case bodyMass
  case bodyFatPercentage
  case leanBodyMass
}

/// ヘルスケアのサンプル1つ。HealthKit の型は持たない。
///
/// `value` は HealthKit が返したままの単位で持つ。体重と除脂肪量はキログラム、
/// 体脂肪率は 0.2 のような割合。
struct HealthBodySample: Equatable {
  let kind: HealthBodyKind
  let start: Date
  let value: Double
  /// 書き込んだアプリの Bundle ID
  let sourceBundleID: String
}

/// ヘルスケアの体組成を、BiteLog の体組成1件にまとめる。
///
/// 取り込むのは InBody のアプリが書いた値だけ。ほかの体重計のアプリが書いた値や、
/// 手で入れた値、Apple Watch の値を拾うと、同じ測定が二重に入る。
enum HealthBodyImport {
  /// InBody+ と InBody の Bundle ID
  static let inBodySources: Set<String> = ["com.inbodyfitplus.appname", "com.inbody.inbody2014"]

  /// CSV 取り込みや手動入力と区別できるようにする
  static let inputMethod = "InBody からヘルスケア経由"

  /// 同じ分に書かれたサンプルを1件にまとめる。早い順に返す。
  ///
  /// 秒は切り捨てる。HealthPlanet の CSV 取り込みと同じ規則で、同じ測定が別の行にならないようにする。
  /// 同じ分に同じ種類が複数あるときは、あとのものを取る。
  static func measurements(
    from samples: [HealthBodySample], acceptedSources: Set<String> = inBodySources,
    timeZone: TimeZone = .current
  ) -> [BodyMeasurementCreateDTO] {
    let accepted = samples.filter { acceptedSources.contains($0.sourceBundleID) }
    let byMinute = Dictionary(grouping: accepted) {
      BodyMeasurementCreateDTO.truncatedToMinute($0.start)
    }

    return byMinute.keys.sorted().map { minute in
      let group = (byMinute[minute] ?? []).sorted { $0.start < $1.start }
      func value(_ kind: HealthBodyKind) -> Double? {
        group.last { $0.kind == kind }?.value
      }
      let weight = value(.bodyMass)
      let bodyFat = value(.bodyFatPercentage).map(percent)
      let lean = value(.leanBodyMass)

      return BodyMeasurementCreateDTO(
        sourceDate: BodyMeasurementDTO.formatDay(minute, timeZone: timeZone),
        measuredAt: BodyMeasurementCreateDTO.measuredAtString(minute),
        measurementIndex: 0,
        itemCount: [weight, bodyFat, lean].compactMap { $0 }.count,
        inputMethod: inputMethod,
        weightKg: weight,
        bodyFatPercent: bodyFat,
        leanBodyMassKg: lean)
    }
  }

  /// 0.2 を 20.0 にする。掛け算の誤差で 22.299999999999997 のような値が出るので、小数3桁に丸める
  private static func percent(_ fraction: Double) -> Double {
    (fraction * 100 * 1000).rounded() / 1000
  }
}
