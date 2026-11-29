import Foundation

/// 体組成計で測っている間の段階。いま何をすればよいかを、段階ごとに1か所で決める。
///
/// シートの中央の大きな表示も、カードの下段の1行も、ここから引く。
/// 段階の見せ方を直すときに、2つの画面で文言がずれないようにするため。
enum MeasurementStage: Equatable, CaseIterable {
  case searching
  /// 体重計に乗って待っている。体重計は測り終えるまで応答しないので、
  /// アプリは乗ったことを知れない。この段階は「乗ってください」から「乗ったまま待つ」まで続く。
  case waitingForStep
  /// 測り終えた。体重計は測り終えてから応答するので、降りてよい
  case reading
  case failed

  /// 失敗は `Activity` に無い。失敗の画面には `.failed` を別に渡す
  init?(activity: BodyCompositionModel.Activity) {
    switch activity {
    case .idle: return nil
    case .searching: self = .searching
    case .waitingForStep: self = .waitingForStep
    case .reading: self = .reading
    }
  }

  /// 段階の見せ方の表。見出しは、いま利用者がすることを言う。
  /// 体組成計とのやり取りのような仕組みは見せない。乗る人が知りたいのは、待つのか、乗るのか、
  /// 降りてよいのかだけなので。
  struct Content {
    /// 大きな丸い印の中の絵
    let symbol: String
    let title: String
    /// 見出しの下の補足。失敗は文面が測るたびに変わるので持たない
    let detail: String?
  }

  var content: Content {
    switch self {
    case .searching:
      return Content(
        symbol: "ellipsis",
        title: NSLocalizedString("Please wait a moment", comment: "Scale stage title"),
        detail: NSLocalizedString(
          "We'll let you know here when to step on. If nothing changes for a while, press the scale's communication button while it is off",
          comment: "Scale stage detail"))
    case .waitingForStep:
      return Content(
        symbol: "shoeprints.fill",
        title: NSLocalizedString("Step on the scale", comment: "Scale stage title"),
        detail: NSLocalizedString(
          "Stay on the scale until it finishes", comment: "Scale stage detail"))
    case .reading:
      return Content(
        symbol: "checkmark",
        title: NSLocalizedString("You can step off now", comment: "Scale stage title"),
        detail: NSLocalizedString(
          "Measurement complete. Your result will appear shortly", comment: "Scale stage detail"))
    case .failed:
      return Content(
        symbol: "exclamationmark.triangle",
        title: NSLocalizedString("Could not measure", comment: "Scale stage title"),
        detail: nil)
    }
  }

  /// カードの下段の1行。シートと同じ見出しを出し、シートを閉じても同じ言葉で続きが分かるようにする。
  ///
  /// 結果を開いたまま次を待っているときは、乗り直せば切り替わることを伝える。
  /// 結果を見ている人に「乗ってください」と出すと、測れていなかったように読める。
  /// 失敗はカードが文面そのものを出すので持たない。
  func cardLine(waitingForNext: Bool) -> String? {
    switch self {
    case .failed: return nil
    case .waitingForStep where waitingForNext:
      return NSLocalizedString(
        "Step on again to see the next result", comment: "Scale import status")
    default: return content.title
    }
  }
}
