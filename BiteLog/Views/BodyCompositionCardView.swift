import SwiftUI

/// 記録の画面の体組成カードの1行。測定1回ぶん。
///
/// 体重計には同じ日に何度も乗るので、1つの数字にまとめず、測った回数だけ行を並べる。
/// 出すのは時刻と、毎日見る項目だけ。残りの項目と前の日との差は開いた先にある。
///
/// 差をここに添えない。1日の上下は食事と水分で大きく振れるので、
/// 並んだ数字の横に差を置くと、読めないものを読ませることになる。
struct BodyMeasurementRow: View {
  let measurement: BodyMeasurementDTO
  /// 項目名を出すか。同じ日の2行目からは数字だけにして、表のように読ませる
  var showsLabels = true

  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  /// 毎日見る項目。すべては開いた先で出す。
  /// 筋肉量と除脂肪量は測った機器によってどちらかしか無い。無いほうは列ごと出ない
  private static let headlineMetrics: [BodyMetric] = [
    .weightKg, .bodyFatPercent, .muscleMassKg, .leanBodyMassKg,
  ]

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      if let measuredAt = measurement.measuredAtDate {
        Text(measuredAt.formatted(date: .omitted, time: .shortened))
          .font(.caption)
          .foregroundStyle(.secondary)
      }

      // 大きな文字では横に並べると数字が折り返して読めなくなる
      if dynamicTypeSize.isAccessibilitySize {
        VStack(alignment: .leading, spacing: 10) { values }
      } else {
        HStack(alignment: .firstTextBaseline, spacing: 8) { values }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  @ViewBuilder
  private var values: some View {
    ForEach(Self.headlineMetrics) { metric in
      // 取れなかった項目は列ごと出さない。空欄は測ったのに読めなかったように見える
      if let value = metric.value(of: measurement) {
        BodyMetricValue(metric: metric, value: value, showsLabel: showsLabels)
      }
    }
  }
}

/// 項目名と数値。カードでも1件の画面でも同じ見た目にする。
struct BodyMetricValue: View {
  let metric: BodyMetric
  let value: Double
  /// 項目名を出すか。並べたときに同じ語を繰り返さないために消せるようにしている
  var showsLabel = true

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      if showsLabel {
        Text(metric.localizedName)
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      HStack(alignment: .firstTextBaseline, spacing: 2) {
        Text(metric.format(value))
          .font(.title3)
          .fontWeight(.semibold)
          .monospacedDigit()
        if !metric.unit.isEmpty {
          Text(metric.unit)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      }
    }
    // 横に並べたときに幅を分け合う。左に寄せると右半分が空いたままになる
    .frame(maxWidth: .infinity, alignment: .leading)
    // 項目名を消しても読み上げでは何の値か分かるようにする
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(metric.localizedName)
    .accessibilityValue("\(metric.format(value)) \(metric.unit)")
  }
}

/// その日に測っていないときに出す行。
///
/// 空欄を出さない。前回いつ何だったかが分かれば、間が空いていることも伝わる。
struct BodyLastMeasuredRow: View {
  let last: BodyCardSummary.LastMeasured

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(
        String(
          format: NSLocalizedString("Last measured %d days ago", comment: "Body card last seen"),
          last.daysAgo)
      )
      .font(.caption)
      .foregroundStyle(.secondary)

      HStack(alignment: .firstTextBaseline, spacing: 16) {
        if let weight = last.weightKg {
          Text("\(BodyMetric.weightKg.format(weight)) kg")
        }
        if let bodyFat = last.bodyFatPercent {
          Text("\(BodyMetric.bodyFatPercent.format(bodyFat)) %")
        }
      }
      .font(.subheadline)
      .monospacedDigit()
      .foregroundStyle(.secondary)
    }
    .accessibilityElement(children: .combine)
  }
}
