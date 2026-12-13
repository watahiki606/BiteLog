import SwiftUI

/// 1日の摂取量を、目標や消費と並べて示す要約。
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
  /// その日に消費したカロリー。あれば目標の代わりに消費と比べ、無ければ目標と比べる
  var burned: BurnedEnergy? = nil
  /// 消費の無い日でも、消費の内訳のぶんの高さを空けるか。
  /// 前後の日のカードと横に並べてめくるので、高さが変わるとカードの上下が切れる
  var reservesBurnedSpace = false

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
      Group {
        if let burned {
          CalorieBalanceView(balance: CalorieBalance(intake: totals.calories, burned: burned))
        } else {
          VStack(spacing: BurnedEnergySum.spacingAbove) {
            CalorieRingView(
              calories: totals.calories, targetCalories: goals.calories, showsRemaining: true,
              isProminent: true
            )
            if reservesBurnedSpace {
              BurnedEnergySum(burned: BurnedEnergy(resting: 0, active: 0))
                .hidden()
            }
          }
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
