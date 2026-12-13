import SwiftUI

/// 1日の摂取量を目標と並べて示す要約。
///
/// カロリーのリングを主役にし、主要3栄養素はその下に添える。毎日は追わない
/// 食物繊維、炭水化物、ミネラルやビタミンは1つの畳みにまとめる。
/// 全部を開いたままにすると要約だけで画面の3分の1を使う。畳みの中でさらに畳むと、
/// 全部を見るのに2回開くことになり、どこまで開けば見終わるのか分からない。
///
/// 下に続く食事の一覧とは別の面として、余白を広く取った1枚のカードにする。
/// 一覧の行と同じ見た目だと、合計と個々の記録の区別がつきにくい。
struct DailyTotalsView: View {
  let totals: NutritionValues
  let goals: NutritionGoalsTargets
  @Binding var showsAllNutrients: Bool
  /// あとから足した栄養素の合計と、値の分かっていた品数
  var addedTotals: NutrientTotals = .empty
  /// プロフィールの性別と年齢で引いた基準値。プロフィールが無ければ空で、値だけを出す
  var referenceGoals: [NutrientID: DietaryReferenceIntakes.Goal] = [:]
  /// 運動などで目標に足す分。反映を入れていない人は nil で、何も出さない。
  ///
  /// 前後の日のカードと横に並べてめくる。帯の高さは先頭のページで決まるので、出すならどの日にも出す。
  var activity: ActivityDay? = nil

  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text(NSLocalizedString("Daily Total", comment: "Daily nutrition summary"))
        .font(.title2.weight(.bold))
        .accessibilityAddTraits(.isHeader)

      summary
    }
    // 大きな文字では数値が「63.7g l…」と切れる。余白より中身の幅を優先する
    .padding(dynamicTypeSize.isAccessibilitySize ? 12 : 20)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      Color(UIColor.secondarySystemGroupedBackground),
      in: RoundedRectangle(cornerRadius: 24, style: .continuous)
    )
    // 影はライトのときだけ。ダークでは地に沈んで見えないので、背景の階層だけで境界を出す
    .shadow(
      color: .black.opacity(colorScheme == .light ? 0.06 : 0), radius: 12, x: 0, y: 4)
  }

  /// カロリーのリングを主役にして中央に大きく置き、主要3栄養素はその下に小さく並べる。
  ///
  /// リングの横にバーを3本並べると、リングの数字とバーの数字が同じ強さで競い、
  /// どこから読めばいいか分からなくなる。
  @ViewBuilder
  private var summary: some View {
    VStack(alignment: .leading, spacing: 20) {
      VStack(spacing: 14) {
        CalorieRingView(
          calories: totals.calories,
          targetCalories: goals.calories + (activity?.added ?? 0), showsRemaining: true,
          isProminent: true
        )

        if let activity {
          ActivityDayLabel(activity: activity, goal: goals.calories)
        }
      }
      .frame(maxWidth: .infinity, alignment: .center)

      // 大きな文字では3列に並べると名前も数値も切れる。従来の縦積みのバーに戻す
      if dynamicTypeSize.isAccessibilitySize {
        VStack(spacing: 8) {
          NutrientBar(
            nutrient: .protein, value: totals.protein, target: goals.protein,
            showsRemaining: true)
          NutrientBar(nutrient: .fat, value: totals.fat, target: goals.fat, showsRemaining: true)
          NutrientBar(
            nutrient: .netCarbs, value: totals.netCarbs, target: goals.netCarbs,
            showsRemaining: true)
        }
      } else {
        HStack(alignment: .top, spacing: 16) {
          NutrientBar(
            nutrient: .protein, value: totals.protein, target: goals.protein,
            showsRemaining: true, isCompact: true)
          NutrientBar(
            nutrient: .fat, value: totals.fat, target: goals.fat, showsRemaining: true,
            isCompact: true)
          NutrientBar(
            nutrient: .netCarbs, value: totals.netCarbs, target: goals.netCarbs,
            showsRemaining: true, isCompact: true)
        }
      }

      // 合計のカードは List の1行なので、DisclosureGroup だと中のカードを押しただけで閉じる
      // 食物繊維と炭水化物も、ほかの栄養素と同じリングのカードで並べる。
      // 1つだけバーや文字の行にすると、どこからがカードの並びなのか分からず、見た目もそろわない
      HeadingDisclosure(isExpanded: $showsAllNutrients) {
        ringGrid(NutrientID.addedNutrients)
          .padding(.top, 8)
      } label: {
        // リストの外では見出しと矢印がリンク色になり、押せる文字が目立ちすぎる。
        // 中身より弱い補助的な操作なので灰色に落とす
        Text(NSLocalizedString("More nutrients", comment: "Disclosure title"))
          .foregroundStyle(.secondary)
      }
      .font(.subheadline)
      .tint(.secondary)
    }
  }
}

extension DailyTotalsView {
  /// 飽和脂肪酸の目標量はエネルギーの割合なので、目標のカロリーに掛けて g に直す
  fileprivate func ringGrid(_ nutrients: [NutrientID]) -> some View {
    NutrientRingGrid(
      nutrients: nutrients, totals: addedTotals, aggregation: .dayTotal, goals: referenceGoals,
      energy: goals.calories,
      carbohydrates: .init(fiber: totals.dietaryFiber, total: totals.carbs, fiberGoal: goals.fiber),
      // 合計のカードの上に重ねるので、一段明るい地にする
      cardBackground: Color(UIColor.tertiarySystemGroupedBackground))
  }
}

/// 1日の目標値。`NutritionGoalsManager` から表示側へ渡すための素の値。
struct NutritionGoalsTargets {
  let calories: Double
  let protein: Double
  let fat: Double
  let netCarbs: Double
  let fiber: Double
}

/// 目標に活動の分をいくつ足したかと、その元になった消費。
///
/// 足した分が無い日も出す。消えていると、読めていないのか、ふだんを超えていないのかが分からない。
struct ActivityDayLabel: View {
  let activity: ActivityDay
  let goal: Double

  var body: some View {
    // 大きな文字では、数字の桁で折り返す行数が変わる。桁の多い日の高さをどの日にも取り、カードの背をそろえる
    lines(for: .credit(ActivityCredit(burned: 9999, usual: 1000)))
      .hidden()
      .overlay(alignment: .top) { lines(for: activity) }
      .accessibilityElement(children: .combine)
  }

  private func lines(for activity: ActivityDay) -> some View {
    let (sum, source) = texts(for: activity)
    return VStack(spacing: 2) {
      Text(sum)
        .font(.subheadline.weight(.semibold))
      Text(source)
        .font(.caption)
        .foregroundStyle(.secondary)
    }
    .monospacedDigit()
    .multilineTextAlignment(.center)
    .fixedSize(horizontal: false, vertical: true)
  }

  private func texts(for activity: ActivityDay) -> (sum: String, source: String) {
    let goal = NutritionFormatter.formatCalories(goal)
    switch activity {
    case .credit(let credit):
      return (
        String(
          format: NSLocalizedString(
            "Goal %1$@ + activity %2$@ kcal", comment: "Goal plus activity"),
          goal, NutritionFormatter.formatCalories(credit.added)),
        String(
          format: NSLocalizedString(
            "Burned %1$@ · Usual %2$@ kcal",
            comment: "Active energy of the day and the usual amount"),
          NutritionFormatter.formatCalories(credit.burned),
          NutritionFormatter.formatCalories(credit.usual))
      )
    case .noRecord:
      return (
        String(format: NSLocalizedString("Goal %@ kcal", comment: "Goal without activity"), goal),
        NSLocalizedString("No calories burned recorded", comment: "No active energy for the day")
      )
    }
  }
}
