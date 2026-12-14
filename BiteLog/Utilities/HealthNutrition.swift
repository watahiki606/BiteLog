import Foundation
import HealthKit

/// 食事の記録の栄養を、ヘルスケアの項目と単位に置き換える。
enum HealthNutrition {
  /// ヘルスケアに書く項目の全部
  static let types: Set<HKQuantityTypeIdentifier> = Set(NutrientID.allCases.compactMap(type))

  /// 食塩相当量は、ナトリウムの量に 2.54 を掛けたもの。食品表示基準（内閣府令）第3条の定義
  private static let saltPerSodium = 2.54

  /// 栄養素を書く先。ヘルスケアに同じ意味の項目が無ければ nil
  static func type(for nutrient: NutrientID) -> HKQuantityTypeIdentifier? {
    switch nutrient {
    case .calories: return .dietaryEnergyConsumed
    case .protein: return .dietaryProtein
    case .fat: return .dietaryFatTotal
    // BiteLog の糖質は、炭水化物から食物繊維を除いた量。ヘルスケアの「糖分」は砂糖やブドウ糖などの
    // 糖類だけを指すので、そこには書かない。食物繊維を足し戻して炭水化物として書く
    case .netCarbs: return .dietaryCarbohydrates
    case .dietaryFiber: return .dietaryFiber
    case .saltEquivalent: return .dietarySodium
    case .saturatedFat: return .dietaryFatSaturated
    case .potassium: return .dietaryPotassium
    case .calcium: return .dietaryCalcium
    case .magnesium: return .dietaryMagnesium
    case .iron: return .dietaryIron
    case .vitaminA: return .dietaryVitaminA
    case .vitaminD: return .dietaryVitaminD
    case .vitaminC: return .dietaryVitaminC
    case .phosphorus: return .dietaryPhosphorus
    case .zinc: return .dietaryZinc
    case .copper: return .dietaryCopper
    case .manganese: return .dietaryManganese
    case .iodine: return .dietaryIodine
    case .selenium: return .dietarySelenium
    case .chromium: return .dietaryChromium
    case .molybdenum: return .dietaryMolybdenum
    case .vitaminE: return .dietaryVitaminE
    case .vitaminK: return .dietaryVitaminK
    case .vitaminB1: return .dietaryThiamin
    case .vitaminB2: return .dietaryRiboflavin
    case .niacin: return .dietaryNiacin
    case .vitaminB6: return .dietaryVitaminB6
    case .vitaminB12: return .dietaryVitaminB12
    case .folate: return .dietaryFolate
    case .pantothenicAcid: return .dietaryPantothenicAcid
    case .biotin: return .dietaryBiotin
    // ヘルスケアにあるのは多価不飽和脂肪酸の全体だけ。n-3系とn-6系を足しても全体とは限らない
    case .n3FattyAcids, .n6FattyAcids: return nil
    }
  }

  /// 食べた量の分の、ヘルスケアの項目ごとの値。
  ///
  /// 分からない栄養素と 0 は書かない。0 を書いても1日の合計は変わらず、ヘルスケアの一覧に行が増えるだけ。
  static func quantities(in amounts: NutrientAmounts) -> [HKQuantityTypeIdentifier: HKQuantity] {
    var quantities: [HKQuantityTypeIdentifier: HKQuantity] = [:]
    for nutrient in NutrientID.allCases {
      guard let type = type(for: nutrient), let amount = amount(of: nutrient, in: amounts),
        amount.isFinite, amount > 0
      else { continue }
      quantities[type] = HKQuantity(unit: unit(of: nutrient), doubleValue: amount)
    }
    return quantities
  }

  /// `stored` を足した量が、`total` の量と同じか。保存と足し算の誤差は許す
  static func isTotal(
    _ total: NutrientAmounts, of stored: [StoredHealthNutrition],
    types: Set<HKQuantityTypeIdentifier>
  ) -> Bool {
    let wanted = quantities(in: total)
    let storedByType = Dictionary(grouping: stored, by: \.sample.key.type)
    return types.allSatisfy { type in
      let unit = baseUnit(of: type)
      let sum = (storedByType[type] ?? []).reduce(0) {
        $0 + $1.sample.quantity.doubleValue(for: unit)
      }
      return isSameAmount(wanted[type]?.doubleValue(for: unit) ?? 0, sum)
    }
  }

  /// 同じ項目どうしの量を比べるときの単位
  static func baseUnit(of type: HKQuantityTypeIdentifier) -> HKUnit {
    type == .dietaryEnergyConsumed ? .kilocalorie() : .gram()
  }

  static func isSameAmount(_ lhs: Double, _ rhs: Double) -> Bool {
    abs(lhs - rhs) <= max(abs(lhs), abs(rhs)) * 1e-6
  }

  /// 書く先の意味に合わせた量。単位は栄養素の定義のまま
  private static func amount(of nutrient: NutrientID, in amounts: NutrientAmounts) -> Double? {
    switch nutrient {
    case .netCarbs: return amounts.core(.netCarbs) + amounts.core(.dietaryFiber)
    case .saltEquivalent: return amounts[.saltEquivalent].map { $0 / saltPerSodium }
    default: return amounts[nutrient]
    }
  }

  private static func unit(of nutrient: NutrientID) -> HKUnit {
    switch nutrient.definition.unit {
    case "kcal": return .kilocalorie()
    case "g": return .gram()
    case "mg": return .gramUnit(with: .milli)
    case "µg": return .gramUnit(with: .micro)
    case let unit: preconditionFailure("HealthKit の単位が決まっていない: \(unit)")
    }
  }
}

/// ヘルスケアに書く値1つ。記録1件から、値の分かっている項目の数だけできる。
struct HealthNutritionSample {
  /// 記録と項目の組。同じ組の値はヘルスケアに1つだけ置く
  struct Key: Hashable {
    let recordID: UUID
    let type: HKQuantityTypeIdentifier
  }

  let key: Key
  /// 記録の日。時刻から切り出すと、旅先で別の日になる
  let logDate: String
  let date: Date
  let foodName: String
  let quantity: HKQuantity

  static func samples(of item: LogItemDTO) -> [HealthNutritionSample] {
    let date = date(of: item)
    let foodName = FoodRow.displayName(brand: item.brandName, product: item.productName)
    return HealthNutrition.quantities(in: item.nutritionValues.amounts).map { type, quantity in
      HealthNutritionSample(
        key: Key(recordID: item.id, type: type), logDate: item.logDate, date: date,
        foodName: foodName, quantity: quantity)
    }
  }

  /// ヘルスケアは時刻で日を分ける。CSV から取り込んだ記録などで時刻が記録の日から外れていれば、
  /// 同じ時刻のまま記録の日へ移す
  private static func date(of item: LogItemDTO) -> Date {
    guard LogItemDTO.formatLogDate(item.timestamp) != item.logDate,
      let day = LogItemDTO.day(fromLogDate: item.logDate)
    else { return item.timestamp }
    return LogItemDTO.timestamp(for: day, now: item.timestamp)
  }

  /// 書き直さなくてよいか。値は保存で丸められるので、誤差を許して比べる
  func hasSameContent(as other: HealthNutritionSample) -> Bool {
    let unit = HealthNutrition.baseUnit(of: key.type)
    return key == other.key && logDate == other.logDate && foodName == other.foodName
      && abs(date.timeIntervalSince(other.date)) < 1
      && HealthNutrition.isSameAmount(
        quantity.doubleValue(for: unit), other.quantity.doubleValue(for: unit))
  }
}

/// BiteLog がヘルスケアに書いてある値1つ。
struct StoredHealthNutrition {
  let uuid: UUID
  /// 同じ組の値は、版の大きいほうが小さいほうを置き換える
  let version: Int
  let sample: HealthNutritionSample
}

/// ヘルスケアを記録に合わせるための書き換え。
struct HealthNutritionChanges {
  var saves: [(sample: HealthNutritionSample, version: Int)] = []
  var deletes: [StoredHealthNutrition] = []

  init(
    wanted: [HealthNutritionSample], stored: [StoredHealthNutrition], now: Date = Date()
  ) {
    var storedByKey: [HealthNutritionSample.Key: StoredHealthNutrition] = [:]
    for entry in stored.sorted(by: { $0.version > $1.version }) {
      if storedByKey[entry.sample.key] == nil {
        storedByKey[entry.sample.key] = entry
      } else {
        deletes.append(entry)
      }
    }
    let version = Int(now.timeIntervalSince1970 * 1000)
    for sample in wanted {
      let current = storedByKey.removeValue(forKey: sample.key)
      if let current, current.sample.hasSameContent(as: sample) { continue }
      saves.append((sample, max(version, (current?.version ?? 0) + 1)))
    }
    deletes += storedByKey.values
  }
}
