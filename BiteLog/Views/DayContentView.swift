import SwiftUI

struct DayContentView: View {
  let date: Date
  let selectedDate: Date
  let onAddTapped: (Date, MealType) -> Void
  var refreshTrigger: Int = 0
  var onSelectDate: (Date) -> Void = { _ in }

  @EnvironmentObject private var nutritionGoalsManager: NutritionGoalsManager
  @Environment(\.scenePhase) private var scenePhase
  @StateObject private var bodyComposition = BodyCompositionModel()

  /// 日ごとの記録。表示中の日と、先に読んでおいた前後の日を持つ。キーが無い日はまだ読んでいない
  @State private var logItemsByDate: [String: [LogItemDTO]] = [:]
  /// 読み込めなかった状態。0件と区別する。同じ見た目で出すと、
  /// 記録が残っているのにもう一度記録し直す操作を誘発する。
  @State private var loadFailed = false
  @State private var failure: OperationFailure?
  @State private var editMode: EditMode = .inactive
  @State private var selectedItemIDs: Set<UUID> = []
  @State private var showsAllNutrients = false
  /// 週の集計を日ごとにまとめた合計。週の帯のリングと、めくる先の合計のカードに出す。
  /// めくる先も出せるよう、前後の週も持つ。
  @State private var weekSummaries: [String: NutrientTotals] = [:]

  @State private var deleteAllTrigger = 0
  @State private var deletedCount = 0

  private var logDateString: String { LogItemDTO.formatLogDate(date) }
  /// 表示中の日の記録を読み終えたか。読み終えるまでは、ほかの日の記録を出さない
  private var isDayLoaded: Bool { logItemsByDate[logDateString] != nil }
  private var dayLogItems: [LogItemDTO] {
    get { logItemsByDate[logDateString] ?? [] }
    nonmutating set { logItemsByDate[logDateString] = newValue }
  }
  private var taskID: String { "\(logDateString)-\(refreshTrigger)-\(deleteAllTrigger)" }
  private var weekDays: [Date] { WeekStripView.days(containing: date) }
  /// 同じ週の中で日を移っても読み直さない。週が変わったときと記録が変わったときだけ読む
  private var weekTaskID: String {
    "\(weekDays.first.map(LogItemDTO.formatLogDate) ?? "")-\(refreshTrigger)-\(deleteAllTrigger)"
  }

  var body: some View {
    Group {
      // 読み込めず手元に何も無いときだけ画面を差し替える。
      // 既に出せている内容があるなら残し、失敗はアラートで伝える。
      if loadFailed && dayLogItems.isEmpty {
        LoadFailureView { await loadLogItems() }
      } else {
        logList
      }
    }
    // スクロールしなくても届くよう、追加の入口を画面の左下に固定する。
    // 食事の種類は時刻から仮に選び、追加画面の上部で切り替えてもらう
    .overlay(alignment: .bottomLeading) {
      AddMealButton(
        onAdd: { onAddTapped(date, MealType.suggested()) },
        // 測る様子はシートが見せる。カードの行までスクロールする必要は無い
        onMeasure: bodyComposition.canMeasure ? { bodyComposition.measureByHand() } : nil
      )
      .padding(.leading, 20)
      .padding(.bottom, 16)
    }
    // 広告はスクロール内容に混ぜず画面下端に固定する。
    // 高さは AdaptiveBannerView が幅に合わせて決めるので、ここで固定しない。
    // 固定すると画面幅によっては広告の下端が切れる。
    .safeAreaInset(edge: .bottom, spacing: 0) {
      AdaptiveBannerView()
        .frame(maxWidth: .infinity)
        // 地を画面の下端まで伸ばす。広告の高さぶんしか塗らないと、
        // 浮いたタブバーの裏で記録の行が見切れたまま残る。
        .background {
          Rectangle()
            .fill(.bar)
            .ignoresSafeArea(edges: .bottom)
        }
    }
    .operationFailureAlert($failure)
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        if !dayLogItems.isEmpty {
          EditButton()
            .environment(\.editMode, $editMode)
        }
      }
      ToolbarItem(placement: .topBarLeading) {
        if editMode == .active && !selectedItemIDs.isEmpty {
          Button(role: .destructive, action: deleteSelectedItems) {
            Label(
              String(
                format: NSLocalizedString("Delete %d items", comment: "Delete multiple items"),
                selectedItemIDs.count),
              systemImage: "trash"
            )
          }
          .tint(.red)
        }
      }
    }
    .onChange(of: editMode) { _, newValue in
      if newValue == .inactive { selectedItemIDs.removeAll() }
    }
    .task(id: taskID) {
      await loadLogItems()
      await loadNeighborDays()
    }
    .task(id: weekTaskID) {
      await loadWeekSummaries()
    }
    // 記録が足されたり直されたりしたら、先に読んでおいた前後の日を捨てる。
    // 編集で別の日へ移った記録が、移る前の日に残って見える
    .onChange(of: refreshTrigger) {
      logItemsByDate = logItemsByDate.filter { $0.key == logDateString }
    }
    // 記録の読み込みとは別に走らせる。体組成が取れなくても記録の表示は待たせない
    .task(id: taskID) {
      await bodyComposition.load(date: date)
    }
    // ヘルスケアに新しく書かれた体組成は、アプリに戻ったときに取り込む
    .onChange(of: scenePhase) { _, phase in
      guard phase == .active else { return }
      Task { await bodyComposition.load(date: date) }
    }
    .onDisappear {
      // 画面を離れたら探すのをやめる。つないだまま残すと Bluetooth を掴み続ける
      bodyComposition.stop()
    }
    // 測り始めたらシートを開き、今の段階から結果までを1枚の中で切り替える。
    //
    // 一覧から開くときのように画面を進めると、この画面の onDisappear が走って
    // 続けて乗るための待ち受けが止まる。シートなら下の画面は残るので、待ち受けを
    // 続けたまま結果を見せられる。閉じればカードに戻り、待ち受けもそこに出ている。
    .sheet(
      isPresented: Binding(
        get: { bodyComposition.isMeasurementSheetPresented },
        set: { if !$0 { bodyComposition.dismissMeasurementSheet() } }
      )
    ) {
      measurementSheet
    }
    .onReceive(NotificationCenter.default.publisher(for: .allDataDeleted)) { _ in
      logItemsByDate = [:]
      weekSummaries = [:]
      deleteAllTrigger += 1
    }
  }

  private var logList: some View {
    List(selection: editMode == .active ? $selectedItemIDs : .constant(Set<UUID>())) {
      weekSection

      summarySection

      bodyCompositionSection

      if isDayLoaded {
        ForEach(loggedMealTypes, id: \.self) { mealType in
          mealSection(for: mealType)
        }

        unloggedMealsSection
      } else if !loadFailed {
        // 読み終えるまで、未記録の食事を並べない。何も食べていない日に見える
        ProgressView()
          .frame(maxWidth: .infinity)
          .listRowBackground(Color.clear)
      }
    }
    .listStyle(.insetGrouped)
    // 最後の行が左下の追加ボタンに隠れないよう、下に余白を足す
    .contentMargins(.bottom, 88, for: .scrollContent)
    .environment(\.editMode, $editMode)
    .refreshable {
      await loadLogItems()
    }
    .sensoryFeedback(.impact, trigger: deletedCount)
  }

  // MARK: - 週の帯

  private var weekSection: some View {
    Section {
      WeekStripView(
        selectedDate: date,
        caloriesByDate: weekCalories,
        targetCalories: nutritionGoalsManager.targetCalories,
        onSelect: onSelectDate
      )
      .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
      .listRowBackground(Color.clear)
    }
  }

  private var weekCalories: [String: Double] {
    var calories: [String: Double] = [:]
    for logDate in Set(weekSummaries.keys).union(logItemsByDate.keys) {
      calories[logDate] = totals(on: logDate)?.values.calories
    }
    return calories
  }

  private func totals(on logDate: String) -> NutrientTotals? {
    DayTotals.totals(on: logDate, logItems: logItemsByDate, summaries: weekSummaries)
  }

  // MARK: - 1日の合計

  /// 1日の合計のカード。横にめくると前後の日へ移る。
  ///
  /// めくるのは画面全体ではなく、このカードだけ。画面全体をめくれるようにすると、
  /// 記録の行を左へ払って消す操作でページがめくれ、削除が出ない。
  private var summarySection: some View {
    Section {
      DayPager(selectedDate: date, onSelect: onSelectDate) { day in
        totalsCard(on: day)
          // 影がめくる帯の縁で切れないよう、帯の中で余白を取る。外側はその分を詰めて、
          // ほかの行との間隔を変えない
          .padding(.horizontal, Self.cardShadowMargin)
          .padding(.vertical, Self.cardShadowMargin)
      }
      .padding(.horizontal, -Self.cardShadowMargin)
      .padding(.vertical, -Self.cardShadowMargin)
      // カードの地と角丸は DailyTotalsView が持つ。リストの行の地を敷くと二重になる
      .listRowInsets(EdgeInsets())
      .listRowBackground(Color.clear)
    }
  }

  private static let cardShadowMargin: CGFloat = 16

  /// `day` の合計のカード。まだ読んでいない日は数字を伏せる。
  /// 0 を出すと何も食べていない日に見え、ほかの日の数字を出すと取り違える。
  private func totalsCard(on day: Date) -> some View {
    let totals = totals(on: LogItemDTO.formatLogDate(day))
    let shown = totals ?? .empty
    return DailyTotalsView(
      totals: shown.values,
      goals: NutritionGoalsTargets(
        calories: nutritionGoalsManager.targetCalories,
        protein: nutritionGoalsManager.targetProtein,
        fat: nutritionGoalsManager.targetFat,
        netCarbs: nutritionGoalsManager.targetNetCarbs,
        fiber: nutritionGoalsManager.targetFiber),
      showsAllNutrients: $showsAllNutrients,
      addedTotals: shown,
      referenceGoals: DietaryReferenceIntakes.goalsForSavedProfile()
    )
    .redacted(reason: totals == nil ? .placeholder : [])
  }

  // MARK: - 体組成

  /// 体組成を持っておらず、体組成計も登録していない人には何も出さない。
  ///
  /// 乗った回数だけ行を並べる。同じ日に何度も乗るので1つにまとめない。
  /// 行になっていれば、開いて9項目を見るのも、1件だけ消すのも同じ形で扱える。
  @ViewBuilder
  private var bodyCompositionSection: some View {
    if bodyComposition.isVisible {
      Section {
        let dayMeasurements = bodyComposition.summary?.measurements ?? []
        ForEach(dayMeasurements, id: \.id) { measurement in
          CardNavigationLink {
            BodyMeasurementDetailView(
              measurement: measurement,
              reference: bodyComposition.reference(for: measurement),
              onDelete: { await bodyComposition.delete(measurement) }
            )
          } label: {
            // 1回ごとに別のカードなので、どのカードにも項目名を出す。
            // 名前の無いカードは、上のカードと見比べないと何の数字か分からない
            BodyMeasurementRow(measurement: measurement, showsLabels: true)
          }
          // 食品マスタの削除と同じ操作。完全スワイプで消えると取り消せない
          .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
              Task { await bodyComposition.delete(measurement) }
            } label: {
              Label(
                NSLocalizedString("Delete", comment: "Delete button"), systemImage: "trash")
            }
          }
        }

        if let last = bodyComposition.summary?.lastMeasured {
          BodyLastMeasuredRow(last: last)
            .cardRow()
        }

        if bodyComposition.showsAction {
          BodyCompositionActionView(
            hasMeasurementToday: !(bodyComposition.summary?.measurements.isEmpty ?? true),
            activity: bodyComposition.activity,
            canMeasure: bodyComposition.canMeasure,
            failure: bodyComposition.manualFailure,
            onMeasure: { bodyComposition.measureByHand() },
            onStop: { bodyComposition.stop() }
          )
          .cardRow()
        }
      } header: {
        Text(NSLocalizedString("Body Composition", comment: "Body composition section"))
          .sectionHeaderAlignedToCard()
      }
      .headerProminence(.increased)
    }
  }

  /// 測定のシート。結果があれば結果、無ければ今の段階か失敗を出す。
  ///
  /// 結果を開いている間も続けて乗るのを待っているので、そのことを下に出す。
  /// 次に乗れば、開いたまま新しい結果に切り替わる。
  @ViewBuilder
  private var measurementSheet: some View {
    Group {
      if let result = bodyComposition.newResult {
        resultSheet(result)
      } else if let stage = bodyComposition.stage {
        ScaleStageView(
          stage: stage,
          failureMessage: bodyComposition.manualFailure,
          // 段階の画面でやめたら、測るのをやめてシートも閉じる
          onStop: { bodyComposition.stop() },
          onRetry: { bodyComposition.measureByHand() },
          onClose: { bodyComposition.dismissMeasurementSheet() }
        )
      }
    }
    .keepsScreenAwake(bodyComposition.isRunning)
  }

  private func resultSheet(_ result: BodyMeasurementDTO) -> some View {
    NavigationStack {
      BodyMeasurementDetailView(
        measurement: result,
        reference: bodyComposition.reference(for: result),
        onDelete: { await bodyComposition.delete(result) }
      )
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button(NSLocalizedString("Done", comment: "Done button")) {
            bodyComposition.dismissMeasurementSheet()
          }
        }
      }
      .safeAreaInset(edge: .bottom, spacing: 0) {
        if bodyComposition.isRunning {
          BodyCompositionActionView(
            hasMeasurementToday: true,
            activity: bodyComposition.activity,
            canMeasure: false,
            failure: nil,
            isWaitingForNext: true,
            onMeasure: {},
            // 結果は開いたまま、待ち受けだけ止める
            onStop: { bodyComposition.stop() }
          )
          .padding(.horizontal, 20)
          .padding(.vertical, 14)
          .background {
            Rectangle()
              .fill(.bar)
              .ignoresSafeArea(edges: .bottom)
          }
        }
      }
    }
  }

  // MARK: - 食事セクション

  /// 記録がある食事タイプ。未記録のものは末尾にまとめるのでここには出さない。
  private var loggedMealTypes: [MealType] {
    MealType.allCases.filter { type in dayLogItems.contains { $0.mealType == type } }
  }

  private var unloggedMealTypes: [MealType] {
    MealType.allCases.filter { type in !dayLogItems.contains { $0.mealType == type } }
  }

  private func items(for mealType: MealType) -> [LogItemDTO] {
    dayLogItems.filter { $0.mealType == mealType }
  }

  private func mealSection(for mealType: MealType) -> some View {
    let mealItems = items(for: mealType)

    return Section {
      ForEach(mealItems, id: \.id) { item in
        ItemRowView(item: item, onUpdate: { updated in
          guard let index = dayLogItems.firstIndex(where: { $0.id == updated.id }) else { return }
          if updated.logDate == logDateString {
            dayLogItems[index] = updated
          } else {
            // 移った先の日の記録や週の集計が古いまま残ると、めくった先に移す前の数字が出る
            logItemsByDate = LogItemsByDate.moving(updated, in: logItemsByDate)
            Task {
              await loadWeekSummaries()
              await loadNeighborDays()
            }
          }
        })
        .cardRow()
        .tag(item.id)
      }
      .onDelete { indexSet in
        let itemsToDelete = indexSet.map { mealItems[$0] }
        Task { await deleteItems(itemsToDelete) }
      }
    } header: {
      mealHeader(for: mealType, totalCalories: totals(for: mealItems).calories)
        .sectionHeaderAlignedToCard()
    }
    .headerProminence(.increased)
  }

  private func mealHeader(for mealType: MealType, totalCalories: Double) -> some View {
    HStack(spacing: 6) {
      Image(systemName: mealType.iconName)
        .foregroundStyle(mealType.accentColor)
        .accessibilityHidden(true)

      Text(mealType.localizedName)

      Spacer(minLength: 8)

      // 追加は左下のボタンにまとめた。見出しごとに置くと入口が散らばる
      CalorieLabel(calories: totalCalories, textStyle: .subheadline)
        .foregroundStyle(.secondary)
    }
    .textCase(nil)
  }

  /// 未記録の食事をまとめた1セクション。
  ///
  /// 食事ごとに空のセクションを立てると、何も食べていない日ほど画面が縦に長くなる。
  @ViewBuilder
  private var unloggedMealsSection: some View {
    let types = unloggedMealTypes
    if !types.isEmpty {
      Section {
        ForEach(types, id: \.self) { mealType in
          HStack(spacing: 0) {
            Button {
              onAddTapped(date, mealType)
            } label: {
              Label(
                String(
                  format: NSLocalizedString("Add %@", comment: "Add meal type"),
                  mealType.localizedName),
                systemImage: mealType.iconName
              )
              .frame(maxWidth: .infinity, alignment: .leading)
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.tint)

            Menu {
              Button {
                Task { await copyPreviousDayMeals(for: mealType) }
              } label: {
                Label(
                  String(
                    format: NSLocalizedString(
                      "Copy yesterday's %@", comment: "Copy previous day meal"),
                    mealType.localizedName),
                  systemImage: "arrow.counterclockwise")
              }
            } label: {
              Image(systemName: "ellipsis")
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
            }
            .accessibilityLabel(
              String(
                format: NSLocalizedString("More options for %@", comment: "Meal options menu"),
                mealType.localizedName))
          }
          .cardRow(verticalPadding: 2)
        }
      } header: {
        Text(NSLocalizedString("Not logged yet", comment: "Section for meals without records"))
          .sectionHeaderAlignedToCard()
      }
    }
  }

  // MARK: - 集計

  private typealias Totals = (
    calories: Double, protein: Double, fat: Double, netCarbs: Double, fiber: Double, carbs: Double
  )

  private func totals(for items: [LogItemDTO]) -> Totals {
    items.reduce((0, 0, 0, 0, 0, 0)) { result, item in
      (
        result.0 + item.calories, result.1 + item.protein, result.2 + item.fat,
        result.3 + item.netCarbs, result.4 + item.dietaryFiber, result.5 + item.carbohydrates
      )
    }
  }

  // MARK: - API操作

  private func loadLogItems() async {
    let logDate = logDateString
    do {
      logItemsByDate[logDate] = try await APIClient.shared.fetchLogItems(logDate: logDate)
      loadFailed = false
    } catch {
      // 続けて日を移ると前の読み込みが取り消される。これは失敗ではない
      guard !Task.isCancelled else { return }
      // 握りつぶすと、その日が「何も食べていない日」に見えて二重記録を招く。
      if (logItemsByDate[logDate] ?? []).isEmpty {
        loadFailed = true
      } else {
        failure = .refreshing(error)
      }
    }
  }

  /// 前後の日の記録を先に読んでおく。合計のカードをめくった先で、記録を読み終えるのを
  /// 待たずに記録の行まで出せる。
  ///
  /// 読めなくても伝えない。めくった先でその日を読み直し、失敗はそこで伝える。
  private func loadNeighborDays() async {
    let calendar = Calendar.current
    let today = calendar.startOfDay(for: Date())
    for offset in [-1, 1] {
      guard
        let day = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: date)),
        day <= today
      else { continue }
      let logDate = LogItemDTO.formatLogDate(day)
      guard logItemsByDate[logDate] == nil else { continue }
      if let items = try? await APIClient.shared.fetchLogItems(logDate: logDate) {
        logItemsByDate[logDate] = items
      }
    }
  }

  /// 週の帯のリングとめくる先のカードは、記録を読むまでのつなぎなので、読めなくても
  /// 画面を差し替えたりアラートを出したりはしない。リングは空、カードは数字を伏せたまま、
  /// 記録の表示はそのまま使える。
  private func loadWeekSummaries() async {
    let calendar = Calendar.current
    guard let first = weekDays.first, let last = weekDays.last,
      let from = calendar.date(byAdding: .weekOfYear, value: -1, to: first),
      let to = calendar.date(byAdding: .weekOfYear, value: 1, to: last)
    else { return }
    var days: [String] = []
    var day = from
    while day <= to {
      days.append(LogItemDTO.formatLogDate(day))
      guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
      day = next
    }
    do {
      let summary = try await APIClient.shared.fetchDailySummary(
        from: LogItemDTO.formatLogDate(from), to: LogItemDTO.formatLogDate(to))
      weekSummaries = DayTotals.summaries(summary, days: days)
    } catch {
      // 続けてめくると読み込みが取り消される。その失敗で今のリングを消さない
      guard !Task.isCancelled else { return }
      weekSummaries = [:]
    }
  }

  private func copyPreviousDayMeals(for mealType: MealType) async {
    let calendar = Calendar.current
    let previousDay = calendar.date(byAdding: .day, value: -1, to: date)!
    let previousDayString = LogItemDTO.formatLogDate(previousDay)

    do {
      let previousItems = try await APIClient.shared.fetchLogItems(logDate: previousDayString)
      let filtered = previousItems.filter { $0.mealType == mealType }
      // 前日に記録が無いと何も起きない。押しても無反応だと壊れたように見えるので伝える。
      guard !filtered.isEmpty else {
        failure = OperationFailure(
          title: NSLocalizedString("Nothing to copy", comment: "Copy previous day empty title"),
          message: String(
            format: NSLocalizedString(
              "There is no %@ logged for yesterday.", comment: "Copy previous day empty message"),
            mealType.localizedName))
        return
      }

      let dtos = filtered.map { prev in
        LogItemCreateDTO(
          id: UUID().uuidString,
          timestamp: ISO8601DateFormatter().string(from: LogItemDTO.timestamp(for: date)),
          logDate: logDateString,
          mealType: mealType.rawValue,
          numberOfServings: prev.numberOfServings,
          foodMasterId: prev.foodMaster?.id.uuidString,
          nutritionSnapshot: prev.nutritionSnapshot
        )
      }
      _ = try await APIClient.shared.batchCreateLogItems(dtos)
      await loadLogItems()
    } catch {
      failure = .saving(error)
    }
  }

  private func deleteItems(_ items: [LogItemDTO]) async {
    for item in items {
      do {
        try await APIClient.shared.deleteLogItem(id: item.id)
        // 消している間に日を移っても、消した記録の日から除く
        logItemsByDate[item.logDate]?.removeAll { $0.id == item.id }
        deletedCount += 1
      } catch {
        // 消えたように見えて消えていない状態を残さない。
        // 行は手元に残したまま、削除できなかったことを伝える。
        failure = .deleting(error)
        return
      }
    }
  }

  private func deleteSelectedItems() {
    let toDelete = dayLogItems.filter { selectedItemIDs.contains($0.id) }
    selectedItemIDs.removeAll()
    editMode = .inactive
    Task { await deleteItems(toDelete) }
  }
}

// MARK: - 追加ボタン

/// 画面の左下に浮かべる、食事を追加する丸いボタン。
///
/// タップは食事の追加だけにする。1日に何度も押すので、メニューを挟んで手数を増やさない。
/// 体重を測れる日は、長押しですぐ測り始める。
///
/// 長押しは `onTapGesture` と重ねず、ボタンと同時に受ける。重ねると長押しは、
/// タップが諦める約0.75秒後まで待たされ、秒数を縮めても速くならない。
private struct AddMealButton: View {
  let onAdd: () -> Void
  /// 体重を測れる日だけ渡す。渡さない日は長押ししても何もしない
  var onMeasure: (() -> Void)?

  /// 長押しが成立したか。長押しして離したときにもボタンの動作が走るので、
  /// それを1回だけ止めるために持つ
  @State private var didLongPress = false

  @ScaledMetric(relativeTo: .title2) private var scaledSize: CGFloat = 60

  /// 大きな文字でも記録を覆いすぎないところで止める。
  private var size: CGFloat { min(scaledSize, 76) }

  var body: some View {
    Button {
      if didLongPress {
        didLongPress = false
        return
      }
      onAdd()
    } label: {
      Image(systemName: "plus")
        .font(.title2.weight(.semibold))
        .foregroundStyle(.white)
        .frame(width: size, height: size)
        .background(Circle().fill(.tint))
        .shadow(color: .black.opacity(0.2), radius: 8, x: 0, y: 4)
        .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .simultaneousGesture(
      // 毎朝のことなので、標準の0.5秒では待たされる感じが残る
      LongPressGesture(minimumDuration: 0.35)
        // 押し始めに印を消す。長押しのあと指をボタンの外へずらして離すと
        // ボタンの動作が来ないので、印が残ったままだと次のタップが無視される
        .onChanged { _ in didLongPress = false }
        .onEnded { _ in
          // 測れない日も印は立てる。長押しして離しただけで食事の追加画面を開かない
          didLongPress = true
          onMeasure?()
        }
    )
    .accessibilityLabel(NSLocalizedString("Add Meal", comment: "Navigation title"))
    // 長押しは読み上げでは届かないので、同じ操作を項目の動作として選べるようにする
    .accessibilityActions {
      if let onMeasure {
        Button(
          NSLocalizedString("Measure Weight", comment: "Add button accessibility action"),
          action: onMeasure)
      }
    }
  }
}

// MARK: - LogItemDTO extension

extension LogItemDTO {
  static func formatLogDate(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyy-MM-dd"
    return formatter.string(from: date)
  }

  /// `formatLogDate` の逆。読んだ日を書き戻すと同じ文字列になるよう、書式の作りをそろえる
  static func day(fromLogDate logDate: String) -> Date? {
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyy-MM-dd"
    return formatter.date(from: logDate)
  }

  /// 記録の時刻。対象の日に、いま記録している時刻を合わせる。
  ///
  /// 画面が持っている日付をそのまま使うと、時刻が画面の状態の副産物になる。
  /// ログのタブをもう一度タップすると `startOfDay` で 00:00 に固定され、
  /// 日付を前後に動かすとアプリ起動時の時刻を引きずる。
  /// 実際、2026年の記録の47%が00時台に集まっていた。
  ///
  /// 日内の並び順は timestamp の昇順なので、同着だと順序が決まらない。
  static func timestamp(for day: Date, now: Date = Date()) -> Date {
    let calendar = Calendar.current
    let time = calendar.dateComponents([.hour, .minute, .second], from: now)
    return calendar.date(
      bySettingHour: time.hour ?? 0, minute: time.minute ?? 0, second: time.second ?? 0,
      of: day) ?? day
  }
}
