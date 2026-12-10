import Foundation

/// 自分についての情報。生年月日と性別。
///
/// ビタミンやミネラルの目安量を、年齢と性別から決めるのに使う。
/// 端末の中にだけ持ち、サーバーには送らない。
struct PersonalProfile: Equatable, Codable {
  enum Sex: UInt8, CaseIterable, Codable {
    case male = 0
    case female = 1
  }

  /// 年・月・日だけを持つ。時刻もタイムゾーンも持たない暦の日付
  var birthDate: DateComponents
  var sex: Sex

  static let storageKey = "PersonalProfile"

  static func load(defaults: UserDefaults = .standard) -> PersonalProfile? {
    guard let data = defaults.data(forKey: storageKey) else { return nil }
    return try? JSONDecoder().decode(PersonalProfile.self, from: data)
  }

  static func save(_ profile: PersonalProfile, defaults: UserDefaults = .standard) {
    guard let data = try? JSONEncoder().encode(profile) else { return }
    defaults.set(data, forKey: storageKey)
  }

  /// その日の満年齢
  func age(on today: Date = Date(), calendar: Calendar = .current) -> Int? {
    guard let birth = calendar.date(from: birthDate) else { return nil }
    return calendar.dateComponents([.year], from: birth, to: today).year
  }

  /// 「42歳 · 女性」。プロフィールの一覧に添える要約
  func summary(today: Date = Date(), calendar: Calendar = .current) -> String {
    var parts: [String] = []
    if let age = age(on: today, calendar: calendar) {
      parts.append(String(format: NSLocalizedString("%d years old", comment: "Age"), age))
    }
    parts.append(PersonalProfileFormat.sex(sex))
    return parts.joined(separator: " · ")
  }
}
