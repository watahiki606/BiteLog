import SwiftUI

/// 1日ぶんのページを横にめくって、前後の日へ移る。
///
/// 隣の日のページは、めくる前から描いておく。指に合わせてその日の中身が横から見えてくる。
/// 今日より先へはめくれない。週の帯で選べる範囲に合わせる。
struct DayPager<Page: View>: View {
  let selectedDate: Date
  let onSelect: (Date) -> Void
  @ViewBuilder let page: (Date) -> Page

  private var calendar: Calendar { .current }
  private var today: Date { calendar.startOfDay(for: Date()) }
  private var selectedPage: Int { DayPage.page(containing: selectedDate, calendar: calendar) }

  var body: some View {
    HorizontalPager(
      pages: DayPage.pages(selected: selectedDate, today: today, calendar: calendar),
      selectedPage: selectedPage,
      onSelect: { onSelect(DayPage.date(onPage: $0, calendar: calendar)) }
    ) { index in
      page(DayPage.date(onPage: index, calendar: calendar))
    }
    .accessibilityElement(children: .contain)
    // めくる操作は読み上げでは届かないので、同じ移動を項目の動作として選べるようにする
    .accessibilityActions {
      Button(NSLocalizedString("Previous day", comment: "Day pager")) {
        onSelect(DayPage.date(onPage: selectedPage - 1, calendar: calendar))
      }
      if selectedPage < DayPage.page(containing: today, calendar: calendar) {
        Button(NSLocalizedString("Next day", comment: "Day pager")) {
          onSelect(DayPage.date(onPage: selectedPage + 1, calendar: calendar))
        }
      }
    }
  }
}

/// 1日を1ページとしたときの番号の計算。
enum DayPage {
  /// ページ番号を数え始める日。今日を基準にすると、日が変わったときに番号の指す日がずれる。
  private static var pageOrigin: Date { Date(timeIntervalSinceReferenceDate: 0) }

  /// `date` を含む日のページ番号。
  static func page(containing date: Date, calendar: Calendar = .current) -> Int {
    calendar.dateComponents(
      [.day], from: calendar.startOfDay(for: pageOrigin), to: calendar.startOfDay(for: date)
    ).day ?? 0
  }

  /// `page` の日の始まり。
  static func date(onPage page: Int, calendar: Calendar = .current) -> Date {
    let origin = calendar.startOfDay(for: pageOrigin)
    return calendar.date(byAdding: .day, value: page, to: origin) ?? origin
  }

  /// めくれるページの範囲。暦からはいくらでも過去を選べるので、選んだ日までは必ず含める。
  /// 今日より先には記録が無いので、最後は今日で止める。
  static func pages(
    selected: Date, today: Date, calendar: Calendar = .current
  ) -> ClosedRange<Int> {
    min(0, page(containing: selected, calendar: calendar))...page(containing: today, calendar: calendar)
  }
}
