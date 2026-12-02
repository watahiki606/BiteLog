import Foundation
import Testing

@testable import BiteLog

/// 記録を別の日へ移したあと、先に読んでおいた日ごとの記録をどう残すか。
struct LogItemsByDateTests {

  private static func item(on logDate: String, id: UUID = UUID()) -> LogItemDTO {
    let food = FoodMasterDTO(
      id: UUID(), brandName: "架空商店", productName: "試作おにぎり", calories: 180, dietaryFiber: 1,
      netCarbs: 38, fat: 1, protein: 4, portionSize: 1, portionUnit: "個",
      uniqueKey: "架空商店|試作おにぎり|個", usageCount: 3, lastNumberOfServings: 1)
    return LogItemDTO(
      id: id, timestamp: Date(timeIntervalSince1970: 1_767_220_241), logDate: logDate,
      mealType: .lunch, numberOfServings: 1, isMasterDeleted: false, foodMaster: food,
      nutritionSnapshot: nil)
  }

  @Test func 移した記録は元の日から外れて同じ日のほかの記録は残る() {
    let moving = Self.item(on: "2026-12-02")
    let staying = Self.item(on: "2026-12-02")
    var moved = moving
    moved.logDate = "2026-12-01"

    let result = LogItemsByDate.moving(moved, in: ["2026-12-02": [staying, moving]])

    #expect(result["2026-12-02"]?.map(\.id) == [staying.id])
  }

  /// 前後の日は先に読んである。残すと、移った先の日をめくっても移した記録が出ず、合計にも入らない
  @Test func 移った先の日は読み直すよう読み置きを捨てる() {
    let moving = Self.item(on: "2026-12-02")
    var moved = moving
    moved.logDate = "2026-12-01"

    let result = LogItemsByDate.moving(
      moved, in: ["2026-12-02": [moving], "2026-12-01": [Self.item(on: "2026-12-01")]])

    #expect(result["2026-12-01"] == nil)
  }

  @Test func 関わらない日の読み置きはそのまま() {
    let moving = Self.item(on: "2026-12-02")
    var moved = moving
    moved.logDate = "2026-11-25"
    let other = Self.item(on: "2026-12-03")

    let result = LogItemsByDate.moving(
      moved, in: ["2026-12-02": [moving], "2026-12-03": [other]])

    #expect(result["2026-12-03"]?.map(\.id) == [other.id])
  }
}
