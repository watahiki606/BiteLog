import Foundation
import Testing

@testable import BiteLog

/// 記録の更新では、変わった項目だけをサーバーに送る。
struct LogItemUpdateDTOTests {

  private static let logDate = "2026-01-01"
  private static let sameDay = LogItemDTO.day(fromLogDate: logDate)!

  private static func item(mealType: MealType, servings: Double) -> LogItemDTO {
    let food = FoodMasterDTO(
      id: UUID(), brandName: "架空商店", productName: "試作おにぎり", calories: 180, dietaryFiber: 1,
      netCarbs: 38, fat: 1, protein: 4, portionSize: 1, portionUnit: "個",
      uniqueKey: "架空商店|試作おにぎり|個", usageCount: 3, lastNumberOfServings: 1)
    return LogItemDTO(
      id: UUID(), timestamp: Date(timeIntervalSince1970: 1_767_220_241), logDate: logDate,
      mealType: mealType, numberOfServings: servings, isMasterDeleted: false, foodMaster: food,
      nutritionSnapshot: nil)
  }

  @Test func 食事だけ変えたら量は送らない() {
    let dto = LogItemUpdateDTO(
      changesFrom: Self.item(mealType: .lunch, servings: 2), numberOfServings: 2, mealType: .breakfast,
      day: Self.sameDay)

    #expect(dto.mealType == "Breakfast")
    #expect(dto.numberOfServings == nil)
    #expect(dto.timestamp == nil)
    #expect(dto.logDate == nil)
  }

  @Test func 量だけ変えたら食事は送らない() {
    let dto = LogItemUpdateDTO(
      changesFrom: Self.item(mealType: .lunch, servings: 2), numberOfServings: 3, mealType: .lunch,
      day: Self.sameDay)

    #expect(dto.numberOfServings == 3)
    #expect(dto.mealType == nil)
    #expect(dto.timestamp == nil)
    #expect(dto.logDate == nil)
  }

  @Test func 何も変えなければ何も送らない() {
    let dto = LogItemUpdateDTO(
      changesFrom: Self.item(mealType: .dinner, servings: 1.5), numberOfServings: 1.5, mealType: .dinner,
      day: Self.sameDay)

    #expect(dto.numberOfServings == nil)
    #expect(dto.mealType == nil)
    #expect(dto.timestamp == nil)
    #expect(dto.logDate == nil)
  }

  @Test func 日付だけ変えたら量と食事は送らない() {
    let previousDay = LogItemDTO.day(fromLogDate: "2025-12-31")!

    let dto = LogItemUpdateDTO(
      changesFrom: Self.item(mealType: .dinner, servings: 1.5), numberOfServings: 1.5, mealType: .dinner,
      day: previousDay)

    #expect(dto.logDate == "2025-12-31")
    #expect(dto.numberOfServings == nil)
    #expect(dto.mealType == nil)
  }

  /// 書き出した CSV は時刻の日付を使う。日付だけ動かすと、CSV では元の日の記録になる
  @Test func 日付を変えたら時刻も同じ日へ動かして時と分は残す() throws {
    let item = Self.item(mealType: .dinner, servings: 1.5)
    let previousDay = LogItemDTO.day(fromLogDate: "2025-12-31")!

    let dto = LogItemUpdateDTO(
      changesFrom: item, numberOfServings: 1.5, mealType: .dinner, day: previousDay)

    let sent = try #require(dto.timestamp.flatMap(BodyMeasurementDTO.date(fromTimestamp:)))
    let calendar = Calendar.current
    #expect(LogItemDTO.formatLogDate(sent) == "2025-12-31")
    #expect(
      calendar.dateComponents([.hour, .minute, .second], from: sent)
        == calendar.dateComponents([.hour, .minute, .second], from: item.timestamp))
  }

  @Test func 日付の文字列は読んで書き戻すと同じになる() {
    #expect(LogItemDTO.day(fromLogDate: "2026-03-09").map(LogItemDTO.formatLogDate) == "2026-03-09")
    #expect(LogItemDTO.day(fromLogDate: "2026-12-31").map(LogItemDTO.formatLogDate) == "2026-12-31")
  }
}
