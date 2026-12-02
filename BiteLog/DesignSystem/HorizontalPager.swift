import SwiftUI

/// 横にページをめくる帯。ページは容れ物の幅いっぱいに並べ、指を離した時点で行き先のページを選ぶ。
///
/// めくる動きは ScrollView のページ送りに任せる。指に合わせて隣のページが見え、
/// 離したときの位置と速さで進むか戻るかが決まり、端では跳ね返る。
/// 手の動きを自分で判定すると、この感触が標準のめくりとずれる。
struct HorizontalPager<Page: View>: View {
  let pages: ClosedRange<Int>
  let selectedPage: Int
  let onSelect: (Int) -> Void
  @ViewBuilder let page: (Int) -> Page

  /// めくって選んだページ。選び直しが返ってきても、そのページへ動かし直さない
  @State private var swipedPage: Int?
  @State private var phase: ScrollPhase = .idle

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView(.horizontal) {
        LazyHStack(spacing: 0) {
          ForEach(pages, id: \.self) { index in
            page(index)
              .containerRelativeFrame(.horizontal)
              // 読み上げは選んでいるページだけをたどる。ページの移動は呼ぶ側が動作として足す
              .accessibilityHidden(index != selectedPage)
              .id(index)
          }
        }
        .scrollTargetLayout()
      }
      .scrollIndicators(.hidden)
      // 行き先は指を離したときに決まるので、そこで選ぶ。止まるまで待つと、ページ送りは
      // 収まって見えてから1pt 未満を1秒ほどかけて詰めるので、その間、見出しや記録が
      // 前のページのまま残る。
      // scrollPosition(id:) は使わない。指で動かしている間に値が変わると、それが
      // スクロールの指示として返ってきて、指を離したときに位置が飛び、1回で2ページ進む
      .scrollTargetBehavior(
        ReportingPagingBehavior { offset in
          // 行き先は、帯の幅や中身が変わったときにも決め直される。指で動かしたときだけ選ぶ
          guard phase == .interacting else { return }
          let target = pages.lowerBound + offset
          guard pages.contains(target), target != selectedPage else { return }
          swipedPage = target
          onSelect(target)
        }
      )
      .onScrollPhaseChange { _, newPhase in
        phase = newPhase
      }
      // ほかの操作で別のページを選んだら、そのページを出す。めくって選んだページなら、
      // 帯はもうそこへ向かって動いている。動かし直すと残りの動きを飛ばしてしまう
      .onChange(of: selectedPage) { _, page in
        if page != swipedPage { proxy.scrollTo(page) }
        swipedPage = nil
      }
      .onAppear {
        proxy.scrollTo(selectedPage)
      }
    }
  }
}

/// 標準のページ送りで行き先を決め、1回で進むのを1ページまでにして、そのページが帯の先頭から
/// 何枚目かを知らせる。
private struct ReportingPagingBehavior: ScrollTargetBehavior {
  let onTarget: (Int) -> Void

  func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
    PagingScrollTargetBehavior().updateTarget(&target, context: context)
    let width = max(context.containerSize.width, 1)
    target.rect.origin.x = PageStep.limited(
      target.rect.minX, from: context.originalTarget.rect.minX, width: width)
    onTarget(Int((target.rect.minX / width).rounded()))
  }
}

enum PageStep {
  /// 払い始めたページから1枚までに収めた行き先の位置。
  ///
  /// 標準のページ送りは、素早く払うと勢いのぶん2ページ以上進む。1日ずつ、1週ずつ移るので、
  /// 1回で飛ばさない。
  static func limited(_ target: CGFloat, from start: CGFloat, width: CGFloat) -> CGFloat {
    min(max(target, start - width), start + width)
  }
}
