import SwiftUI

/// 1日に食べた量と、消費した量。
struct CalorieBalance {
  let intake: Double
  let burned: BurnedEnergy

  /// 画面に出す整数どうしの引き算。丸める前の値で引くと、並んだ数字と1ずれることがある
  private var difference: Int { Int(intake.rounded()) - burned.total }

  var isOver: Bool { difference > 0 }
  var ratio: Double { burned.total > 0 ? intake / Double(burned.total) : 0 }

  /// 「消費より −458」。何と比べた差なのかを、数字と一緒に言う
  var differenceText: String {
    if difference == 0 {
      return NSLocalizedString("Calories.SameAsBurned", comment: "Intake equals burned")
    }
    return String(
      format: NSLocalizedString("Calories.ComparedToBurned", comment: "Intake minus burned"),
      (difference > 0 ? "+" : "−") + String(difference.magnitude))
  }
}

/// 食べた量を、消費した量と比べて示す。上から下へ読む。
///
/// リングは食べた量だけを言い、消費との差を添える。消費が何からできているかは、すぐ下のまとまりで
/// 足し算として見せる。リングの薄い部分とまとまりの地を同じ色にして、リング1周が消費だと分かるようにする。
struct CalorieBalanceView: View {
  let balance: CalorieBalance

  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  private var isLargeText: Bool { dynamicTypeSize.isAccessibilitySize }

  var body: some View {
    VStack(spacing: BurnedEnergySum.spacingAbove) {
      VStack(spacing: 4) {
        ring
        // 大きな文字では差が円に入らないので、円の下へ出す
        if isLargeText { difference(.caption) }
      }
      BurnedEnergySum(burned: balance.burned)
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(
      [
        "\(Self.intakeName) \(NutritionFormatter.formatCalories(balance.intake)) kcal",
        balance.differenceText,
        "\(BurnedEnergySum.totalName) \(balance.burned.total) kcal",
        "\(BurnedEnergySum.restingName) \(balance.burned.resting) kcal",
        "\(BurnedEnergySum.activeName) \(balance.burned.active) kcal",
      ].joined(separator: ", "))
  }

  private var ring: some View {
    CalorieRing(
      ratio: balance.ratio, color: balance.isOver ? .red : Nutrient.calories.color,
      isProminent: true
    ) {
      Text(Self.intakeName)
        .font(.caption.weight(.medium))
        .foregroundStyle(.secondary)
        .lineLimit(1)
      Text(NutritionFormatter.formatCalories(balance.intake))
        .font(.system(.largeTitle, design: .rounded, weight: .bold))
        .monospacedDigit()
        .foregroundStyle(balance.isOver ? Color.red : Color.primary)
        .lineLimit(1)
      if !isLargeText { difference(.footnote) }
    }
  }

  private func difference(_ textStyle: Font.TextStyle) -> some View {
    Text(balance.differenceText)
      .font(.system(textStyle, design: .rounded, weight: .semibold))
      .monospacedDigit()
      .foregroundStyle(balance.isOver ? Color.red : Color.secondary)
      .lineLimit(1)
      .minimumScaleFactor(0.6)
  }

  private static var intakeName: String {
    NSLocalizedString("Calories.Intake", comment: "Calories eaten in the day")
  }
}

/// 「基礎代謝 + 活動 = 消費カロリー」を1つのまとまりで見せる。
struct BurnedEnergySum: View {
  let burned: BurnedEnergy

  /// リングとの間隔。消費の記録が無い日の場所取りでも同じだけ空ける
  static let spacingAbove: CGFloat = 20

  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    content
      .lineLimit(1)
      .minimumScaleFactor(0.6)
      .padding(.vertical, 8)
      .padding(.horizontal, 12)
      .frame(maxWidth: .infinity)
      .background(
        // リングの薄い部分と同じ濃さ
        Nutrient.calories.color.opacity(contrast == .increased ? 0.3 : 0.15),
        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
  }

  /// 大きな文字では横に3つ並ばないので、縦の足し算にする
  @ViewBuilder
  private var content: some View {
    if dynamicTypeSize.isAccessibilitySize {
      VStack(spacing: 4) {
        row(Self.restingName, burned.resting)
        row(Self.activeName, burned.active)
        Divider()
        row(Self.totalName, burned.total, isTotal: true)
      }
    } else {
      HStack(alignment: .lastTextBaseline, spacing: 4) {
        column(Self.restingName, burned.resting)
        sign("+")
        column(Self.activeName, burned.active)
        sign("=")
        column(Self.totalName, burned.total, isTotal: true)
      }
    }
  }

  private func column(_ name: String, _ calories: Int, isTotal: Bool = false) -> some View {
    VStack(spacing: 0) {
      self.name(name)
      value(calories, .title3, isTotal: isTotal)
    }
    .frame(maxWidth: .infinity)
  }

  private func row(_ name: String, _ calories: Int, isTotal: Bool = false) -> some View {
    HStack {
      self.name(name)
      Spacer(minLength: 8)
      value(calories, .body, isTotal: isTotal)
        .layoutPriority(1)
    }
  }

  private func name(_ text: String) -> some View {
    Text(text)
      .font(.caption)
      .foregroundStyle(.secondary)
  }

  private func value(
    _ calories: Int, _ textStyle: Font.TextStyle, isTotal: Bool
  ) -> some View {
    Text(String(calories))
      .font(.system(textStyle, design: .rounded, weight: isTotal ? .bold : .medium))
      .monospacedDigit()
  }

  private func sign(_ text: String) -> some View {
    Text(text)
      .font(.body)
      .foregroundStyle(.secondary)
  }

  static var restingName: String {
    NSLocalizedString("Calories.Resting", comment: "Resting energy burned")
  }
  static var activeName: String {
    NSLocalizedString("Calories.Active", comment: "Active energy burned")
  }
  static var totalName: String {
    NSLocalizedString("Calories.Burned", comment: "Calories burned in the day")
  }
}
