import Foundation

/// 日ごとの記録。ログの画面は、表示中の日と先に読んでおいた前後の日を日付をキーにして持つ。
enum LogItemsByDate {
  /// 記録を別の日へ移したあとの日ごとの記録。元の日から外し、移った先の日の記録は捨てる。
  ///
  /// 移った先の日に手元で足さないのは、一覧の並び順をサーバーと二重に持つことになるため。
  /// 捨てておけば、その日を開くときか前後の日を読むときにサーバーから読み直す。
  static func moving(_ moved: LogItemDTO, in byDate: [String: [LogItemDTO]]) -> [String: [LogItemDTO]] {
    var result = byDate.mapValues { items in items.filter { $0.id != moved.id } }
    result[moved.logDate] = nil
    return result
  }
}
