import SwiftUI

/// 体組成計で測っている間、シートの中央に出す今の段階。
///
/// 大きな丸い印と見出しで、待つのか、乗るのか、降りてよいのかがひと目で分かる。
/// 乗ったあとも測り終わるまで体重計は応答しないので、乗ったあとは「乗ったまま待つ」と伝える。
struct ScaleStageView: View {
  let stage: MeasurementStage
  /// 失敗の文面。失敗以外では使わない
  var failureMessage: String?
  let onStop: () -> Void
  let onRetry: () -> Void
  let onClose: () -> Void

  var body: some View {
    // 大きな文字で中身がシートより高くなっても、スクロールで届くようにする。
    // 収まるときは動かさず、シートの高さいっぱいに中央そろえで広げる
    GeometryReader { proxy in
      ScrollView {
        ScaleStageContent(
          stage: stage, failureMessage: failureMessage,
          onStop: onStop, onRetry: onRetry, onClose: onClose
        )
        .frame(minHeight: proxy.size.height)
      }
      .scrollBounceBehavior(.basedOnSize)
    }
    // 段階が変わったら見出しを読ませる。画面を見ていない人にも乗るタイミングが伝わる
    .onChange(of: stage, initial: true) { _, stage in
      AccessibilityNotification.Announcement(stage.content.title).post()
    }
  }
}

/// 段階の中身。縦に中央そろえで、印、見出し、補足、ボタンの順に並べる。
///
/// 段階の数や何段目かは出さない。乗っている人がすることは見出しだけで分かり、
/// 段階を並べると、利用者には関わりの無い仕組みの区切りを読ませることになる。
///
/// スクロールと読み上げは `ScaleStageView` が持つ。`ImageRenderer` は `ScrollView` を
/// 描けないので、描画ギャラリーはこちらを直接描く。
struct ScaleStageContent: View {
  let stage: MeasurementStage
  var failureMessage: String?
  let onStop: () -> Void
  let onRetry: () -> Void
  let onClose: () -> Void

  var body: some View {
    VStack(spacing: 28) {
      Spacer(minLength: 0)

      ScaleStageBadge(stage: stage)

      VStack(spacing: 10) {
        Text(stage.content.title)
          .font(.title2.bold())
          .accessibilityAddTraits(.isHeader)
        if let detail = stage == .failed ? failureMessage : stage.content.detail {
          Text(detail)
            .font(.body)
            .foregroundStyle(.secondary)
        }
      }
      .multilineTextAlignment(.center)
      // 大きな文字で行が切られないよう、必要な高さを主張する
      .fixedSize(horizontal: false, vertical: true)

      Spacer(minLength: 0)

      actions
    }
    .padding(.horizontal, 24)
    .padding(.vertical, 24)
    .frame(maxWidth: .infinity)
  }

  @ViewBuilder
  private var actions: some View {
    if stage == .failed {
      VStack(spacing: 8) {
        Button(action: onRetry) {
          Text(NSLocalizedString("Measure again", comment: "Body composition card button"))
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)

        Button(NSLocalizedString("Close", comment: "Close button"), action: onClose)
          .controlSize(.large)
      }
    } else {
      Button(NSLocalizedString("Stop", comment: "Scale import button"), action: onStop)
        .controlSize(.large)
    }
  }
}

// MARK: - 丸い印

/// 段階を表す大きな丸い印。`NutrientRing` の地と同じ色の薄い円に、段階の絵を乗せる。
///
/// 段階の違いは絵と見出しの言葉で伝える。待つ間は「…」の点が順に濃くなり、乗る間は足あとが
/// 脈を打つ。どちらも濃さが変わるだけなので、視差効果を減らす設定でも同じ見た目になる。
///
/// 外周に輪は描かない。測り終わるまでの残りは体重計から分からず、輪で表せることが無い。
struct ScaleStageBadge: View {
  let stage: MeasurementStage

  @Environment(\.colorSchemeContrast) private var contrast

  /// 文字サイズには追随させるが、画面を埋めない範囲で頭打ちにする
  @ScaledMetric(relativeTo: .largeTitle) private var scaledSize: CGFloat = 120
  private var size: CGFloat { min(scaledSize, 160) }

  /// 失敗の色は既存の失敗表示が使う赤に合わせる。それ以外はアクセントカラー
  private var color: Color { stage == .failed ? .red : .accentColor }

  var body: some View {
    ZStack {
      Circle()
        .fill(color.opacity(contrast == .increased ? 0.3 : 0.15))

      Image(systemName: stage.content.symbol)
        .font(.system(size: size * 0.4, weight: .semibold))
        .foregroundStyle(color)
        .symbolEffect(.variableColor.iterative, options: .repeating, isActive: stage == .searching)
        .symbolEffect(.pulse, options: .repeating, isActive: stage == .waitingForStep)
    }
    .frame(width: size, height: size)
    .accessibilityHidden(true)
  }
}

// MARK: - 自動ロック

extension View {
  /// 測っている間、画面の自動ロックを止める。待っている間に暗くなると、
  /// いま何をすればよいかが見えなくなる。
  ///
  /// 画面が消えたら、測っていても必ず戻す。
  func keepsScreenAwake(_ active: Bool) -> some View {
    onChange(of: active, initial: true) { _, active in
      UIApplication.shared.isIdleTimerDisabled = active
    }
    .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
  }
}
