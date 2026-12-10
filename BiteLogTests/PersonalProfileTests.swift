import Foundation
import Testing

@testable import BiteLog

/// 自分についての情報の入力と保存。値は架空のもの
struct PersonalProfileTests {

  private static let profile = PersonalProfile(
    birthDate: DateComponents(year: 1990, month: 4, day: 1), sex: .male)

  private static func defaults() -> UserDefaults {
    UserDefaults(suiteName: "PersonalProfileTests-\(UUID().uuidString)")!
  }

  @Test func 初めての入力では生年月日と性別を選ぶまで保存できない() {
    var draft = PersonalProfileDraft(nil)
    #expect(draft.profile == nil)

    draft.birthDate = DateComponents(year: 1990, month: 4, day: 1)
    #expect(draft.profile == nil)

    draft.sex = .male
    #expect(draft.profile == Self.profile)
  }

  @Test func 保存済みの値から始めればそのまま保存できる() {
    #expect(PersonalProfileDraft(Self.profile).profile == Self.profile)
  }

  @Test func 保存した値を読み戻せる() {
    let defaults = Self.defaults()

    PersonalProfile.save(Self.profile, defaults: defaults)

    #expect(PersonalProfile.load(defaults: defaults) == Self.profile)
  }

  @Test func 身長や体型を含む以前の保存値も読める() throws {
    let defaults = Self.defaults()
    let json = Data(
      """
      {"birthDate": {"year": 1990, "month": 4, "day": 1}, "heightCm": 170, "sex": 0, "bodyType": 0}
      """.utf8)
    defaults.set(json, forKey: PersonalProfile.storageKey)

    #expect(PersonalProfile.load(defaults: defaults) == Self.profile)
  }

  @Test func 体組成計の個人データとして保存した古い値からも年齢と性別を読む() {
    let defaults = Self.defaults()
    let json = Data(
      """
      {"nickname": "ME", "birthDate": {"year": 1990, "month": 4, "day": 1}, "heightCm": 170,
       "sex": 0, "bodyType": 0, "clothingWeightKg": 0.5, "region": 1}
      """.utf8)
    defaults.set(json, forKey: PersonalProfile.olderStorageKey)

    #expect(PersonalProfile.load(defaults: defaults) == Self.profile)
  }
}
