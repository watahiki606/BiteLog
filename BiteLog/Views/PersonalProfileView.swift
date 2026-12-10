import SwiftUI

/// 自分についての情報を入力して、端末に保存する。生年月日と性別。
///
/// プロフィールから開く。年齢と性別は、ビタミンやミネラルの目安量を決めるのに使う。
struct PersonalProfileView: View {
  @Environment(\.dismiss) private var dismiss

  /// 保存済みの値。初めてなら nil
  @State private var stored = PersonalProfile.load()
  @State private var draft = PersonalProfileDraft(PersonalProfile.load())

  private var canSave: Bool {
    guard let profile = draft.profile else { return false }
    return profile != stored
  }

  var body: some View {
    Form {
      PersonalProfileForm(draft: $draft)

      Section {
        Button(NSLocalizedString("Save", comment: "Personal profile save")) {
          guard let profile = draft.profile else { return }
          PersonalProfile.save(profile)
          dismiss()
        }
        .disabled(!canSave)
      } footer: {
        Text(
          NSLocalizedString(
            "Kept only on this iPhone. Used to set the recommended amounts of vitamins and minerals from your age and sex.",
            comment: "Personal profile help"))
      }
    }
    .navigationTitle(NSLocalizedString("About Me", comment: "Personal profile title"))
    .navigationBarTitleDisplayMode(.inline)
  }
}

/// 入力の途中の、自分についての情報。生年月日や性別は、初めは決まっていない。
///
/// それらしい初期値を置くと、確かめずに保存されて目安量がずれるので、選ぶまで空にしておく。
struct PersonalProfileDraft: Equatable {
  var birthDate: DateComponents?
  var sex: PersonalProfile.Sex?

  init(_ profile: PersonalProfile?) {
    guard let profile else { return }
    birthDate = profile.birthDate
    sex = profile.sex
  }

  var profile: PersonalProfile? {
    guard let birthDate, let sex else { return nil }
    return PersonalProfile(birthDate: birthDate, sex: sex)
  }
}

/// 自分についての情報の入力欄
private struct PersonalProfileForm: View {
  @Binding var draft: PersonalProfileDraft

  var body: some View {
    Section {
      if let birthDate = draft.birthDate {
        DatePicker(
          NSLocalizedString("Date of Birth", comment: "Personal profile field"),
          selection: Binding(
            get: { PersonalProfileFormat.date(birthDate) },
            set: { draft.birthDate = PersonalProfileFormat.components($0) }
          ),
          in: PersonalProfileFormat.birthDateRange,
          displayedComponents: .date
        )
      } else {
        // 日付の選択は今日から始まるので、そのまま出すと生年月日を遠くまで戻すことになる。
        // 押したときに、多くの人の生年月日に近いところから始める
        HStack {
          Text(NSLocalizedString("Date of Birth", comment: "Personal profile field"))
          Spacer()
          Button(NSLocalizedString("Choose", comment: "Personal profile choose")) {
            draft.birthDate = PersonalProfileFormat.birthDatePickerStart
          }
        }
      }

      Picker(NSLocalizedString("Sex", comment: "Personal profile field"), selection: $draft.sex) {
        Text(NSLocalizedString("Not Set", comment: "Personal profile unset"))
          .tag(PersonalProfile.Sex?.none)
        ForEach(PersonalProfile.Sex.allCases, id: \.self) {
          Text(PersonalProfileFormat.sex($0)).tag(PersonalProfile.Sex?.some($0))
        }
      }
    }
  }
}

/// 入力欄の値の範囲と表記
enum PersonalProfileFormat {
  /// 生年月日を選び始める日。30年前の1月1日
  static var birthDatePickerStart: DateComponents {
    let year = Calendar.current.component(.year, from: Date()) - 30
    return DateComponents(year: year, month: 1, day: 1)
  }

  /// 生年月日は 1900-01-01 から今日まで
  static var birthDateRange: ClosedRange<Date> {
    date(DateComponents(year: 1900, month: 1, day: 1))...Date()
  }

  /// 暦の日付を、いまの暦の正午に置く。日付だけを扱うので、時差で日がずれないようにする
  static func date(_ components: DateComponents) -> Date {
    var noon = components
    noon.hour = 12
    return Calendar.current.date(from: noon) ?? Date()
  }

  static func components(_ date: Date) -> DateComponents {
    let day = Calendar.current.dateComponents([.year, .month, .day], from: date)
    return DateComponents(year: day.year, month: day.month, day: day.day)
  }

  static func sex(_ sex: PersonalProfile.Sex) -> String {
    switch sex {
    case .male: return NSLocalizedString("Male", comment: "Personal profile sex")
    case .female: return NSLocalizedString("Female", comment: "Personal profile sex")
    }
  }
}
