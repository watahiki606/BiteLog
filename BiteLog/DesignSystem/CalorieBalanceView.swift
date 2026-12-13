import SwiftUI

/// 1日に食べた量と、消費した量。
struct CalorieBalance {
  let intake: Double
  let burned: Double

  /// 画面に出す整数どうしの引き算。丸める前の値で引くと、並んだ数字と1ずれることがある
  private var difference: Int { Int(intake.rounded()) - Int(burned.rounded()) }

  var isOver: Bool { difference > 0 }

  var differenceText: String {
    if difference == 0 { return "0" }
    return (difference > 0 ? "+" : "−") + String(difference.magnitude)
  }
}

/// 摂取と消費を左右に、その差をリングの中央に出す。リングは消費に対する摂取の割合。
///
/// 左から「摂取、差、消費」と並べ、どの数字からどの数字を引いたのかが見たまま分かるようにする。
///
/// 高さは `CalorieRingView` とそろえる。前後の日のカードと横に並べてめくるので、
/// 消費の記録がある日と無い日で高さが変わると、カードの上下が切れる。
struct CalorieBalanceView: View {
  let balance: CalorieBalance

  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  private var color: Color { balance.isOver ? .red : Nutrient.calories.color }

  var body: some View {
    content
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(
        [
          "\(Self.intakeName) \(NutritionFormatter.formatCalories(balance.intake)) kcal",
          "\(Self.burnedName) \(NutritionFormatter.formatCalories(balance.burned)) kcal",
          "\(Self.differenceName) \(balance.differenceText) kcal",
        ].joined(separator: ", "))
  }

  /// 大きな文字ではリングの左右に数字が入らないので、リングの下の1行にまとめる。
  @ViewBuilder
  private var content: some View {
    if dynamicTypeSize.isAccessibilitySize {
      VStack(spacing: 4) {
        ring
        Text(
          "\(Self.intakeName) \(NutritionFormatter.formatCalories(balance.intake))  "
            + "\(Self.burnedName) \(NutritionFormatter.formatCalories(balance.burned))"
        )
        .font(.system(.caption, design: .rounded, weight: .semibold))
        .monospacedDigit()
        .lineLimit(1)
        .minimumScaleFactor(0.6)
      }
    } else {
      HStack(spacing: 8) {
        side(Self.intakeName, balance.intake)
        ring
          .layoutPriority(1)
        side(Self.burnedName, balance.burned)
      }
    }
  }

  private var ring: some View {
    CalorieRing(
      ratio: balance.burned > 0 ? balance.intake / balance.burned : 0, color: color,
      isProminent: true
    ) {
      Text(Self.differenceName)
        .font((dynamicTypeSize.isAccessibilitySize ? Font.caption : .subheadline).weight(.medium))
        .foregroundStyle(.secondary)
      Text(balance.differenceText)
        .font(.system(.largeTitle, design: .rounded, weight: .bold))
        .monospacedDigit()
        .foregroundStyle(balance.isOver ? Color.red : Color.primary)
        .lineLimit(1)
      // 大きな文字では3行が円に入りきらず、名前がリングに重なる
      if !dynamicTypeSize.isAccessibilitySize {
        Text(Nutrient.calories.unit)
          .font(.subheadline.weight(.medium))
          .foregroundStyle(.secondary)
      }
    }
  }

  private func side(_ name: String, _ calories: Double) -> some View {
    VStack(spacing: 2) {
      Text(name)
        .font(.subheadline)
        .foregroundStyle(.secondary)
      Text(NutritionFormatter.formatCalories(calories))
        .font(.system(.title3, design: .rounded, weight: .bold))
        .monospacedDigit()
    }
    .lineLimit(1)
    .minimumScaleFactor(0.6)
    .frame(maxWidth: .infinity)
  }

  private static var intakeName: String {
    NSLocalizedString("Calories.Intake", comment: "Calories eaten in the day")
  }
  private static var burnedName: String {
    NSLocalizedString("Calories.Burned", comment: "Calories burned in the day")
  }
  private static var differenceName: String {
    NSLocalizedString("Calories.Difference", comment: "Intake minus burned")
  }
}
