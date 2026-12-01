import SwiftUI
import UIKit

/// 横に払って前後の日へ移る操作の判定。
enum DaySwipe {
  enum Direction: Equatable {
    /// 指を右へ払う
    case previous
    /// 指を左へ払う
    case next
  }

  /// 指を離したときの動きから、どちらの日へ移るかを決める。移らないなら nil。
  ///
  /// 離した位置だけで決めると、短く素早く払ったときに移らない。速さのぶん先まで
  /// 進めた位置で見て、幅の3割を越えたら移る。払いかけて指を戻したときは、
  /// 戻す速さで手前に引き戻されるので移らない。
  static func direction(translation: CGFloat, velocity: CGFloat, width: CGFloat) -> Direction? {
    let projected = translation + velocity * 0.2
    guard abs(projected) >= width * 0.3 else { return nil }
    return projected < 0 ? .next : .previous
  }

  /// 移った先の日の始まり。今日より先へは進まない。週の帯で選べる範囲に合わせる。
  static func destination(
    from date: Date, direction: Direction, today: Date, calendar: Calendar = .current
  ) -> Date? {
    guard
      let moved = calendar.date(
        byAdding: .day, value: direction == .next ? 1 : -1, to: calendar.startOfDay(for: date))
    else { return nil }
    return moved > calendar.startOfDay(for: today) ? nil : moved
  }
}

extension View {
  /// 横に払うと前後の日へ移る。カードは指について動き、移るときは払った向きへ抜けて反対側から戻る。
  func swipesBetweenDays(date: Date, onSelect: @escaping (Date) -> Void) -> some View {
    modifier(DaySwipeModifier(date: date, onSelect: onSelect))
  }
}

private struct DaySwipeModifier: ViewModifier {
  let date: Date
  let onSelect: (Date) -> Void

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var offset: CGFloat = 0
  @State private var width: CGFloat = 0

  func body(content: Content) -> some View {
    content
      .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
      .offset(x: offset)
      .gesture(DaySwipeGesture(onChanged: follow, onEnded: release))
      // 払う操作は読み上げでは届かないので、同じ移動を項目の動作として選べるようにする
      .accessibilityElement(children: .contain)
      .accessibilityActions {
        Button(NSLocalizedString("Previous day", comment: "Day swipe")) { move(.previous) }
        if destination(.next) != nil {
          Button(NSLocalizedString("Next day", comment: "Day swipe")) { move(.next) }
        }
      }
  }

  private func destination(_ direction: DaySwipe.Direction) -> Date? {
    DaySwipe.destination(from: date, direction: direction, today: Date())
  }

  /// 進めない向きへは重く動かし、その先に日が無いことを伝える。
  private func follow(_ translation: CGFloat) {
    let canMove = destination(translation < 0 ? .next : .previous) != nil
    offset = canMove ? translation : translation / 4
  }

  private func release(translation: CGFloat, velocity: CGFloat) {
    guard let direction = DaySwipe.direction(translation: translation, velocity: velocity, width: width),
      destination(direction) != nil
    else {
      withAnimation(.spring(duration: 0.3)) { offset = 0 }
      return
    }
    move(direction)
  }

  /// 日を変えるのは、カードが抜けきってから。抜ける途中で変えると、下の記録の行が
  /// 入れ替わるときにリストがカードの動きを打ち切り、カードが元の位置へ飛ぶ。
  private func move(_ direction: DaySwipe.Direction) {
    guard let destination = destination(direction) else { return }
    guard !reduceMotion, width > 0 else {
      offset = 0
      onSelect(destination)
      return
    }
    let exit = direction == .next ? -width : width
    withAnimation(.easeIn(duration: 0.12)) {
      offset = exit
    } completion: {
      onSelect(destination)
      offset = -exit
      // 反対側へ置いた位置が描かれるのを待ってから戻す。日を変えるとリストが行を入れ替え、
      // その間はカードの位置の変更が画面に出ない。すぐ戻すと反対側の位置が飛ばされ、
      // 抜けた側からそのまま戻ってくる。次の実行周期では足りず、50ms 待つと反対側から入る
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
        withAnimation(.easeOut(duration: 0.2)) { offset = 0 }
      }
    }
  }
}

/// 横に動き始めたときだけ始まるパン。
///
/// SwiftUI の DragGesture はリストの中に置くと縦のスクロールより先に指を取り、
/// カードの上から縦にスクロールできなくなる。UIKit のパンなら、動き始めの向きを見て
/// 縦なら始まらずにスクロールへ譲れる。
private struct DaySwipeGesture: UIGestureRecognizerRepresentable {
  let onChanged: (CGFloat) -> Void
  let onEnded: (_ translation: CGFloat, _ velocity: CGFloat) -> Void

  func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
    let recognizer = UIPanGestureRecognizer()
    recognizer.delegate = context.coordinator
    return recognizer
  }

  func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
    let translation = recognizer.translation(in: recognizer.view).x
    switch recognizer.state {
    case .changed:
      onChanged(translation)
    case .ended:
      onEnded(translation, recognizer.velocity(in: recognizer.view).x)
    case .cancelled, .failed:
      onEnded(0, 0)
    default:
      break
    }
  }

  func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

  final class Coordinator: NSObject, UIGestureRecognizerDelegate {
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
      guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
      let velocity = pan.velocity(in: pan.view)
      return abs(velocity.x) > abs(velocity.y)
    }
  }
}
