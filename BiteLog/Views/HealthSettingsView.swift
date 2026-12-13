import SwiftUI

/// ヘルスケアの何を BiteLog で使うかを選ぶ画面。
///
/// 切り替えを入れた人だけが対象で、入れていない人の記録は何も変わらない。
/// ヘルスケアは読み取りの許可が下りたかを教えないので、読めなかったときは
/// 理由を決めつけず、確かめる場所を伝える。
struct HealthSettingsView: View {
  var body: some View {
    Form {
      BodyImportSection()
      ActivityCreditSection()
    }
    .navigationTitle(NSLocalizedString("Health", comment: "Health settings screen title"))
  }
}

/// InBody がヘルスケアに書いた体組成を、BiteLog に取り込むか。
private struct BodyImportSection: View {
  @AppStorage(HealthBodySync.enabledKey) private var isEnabled = false
  @State private var isWorking = false
  @State private var outcome: Outcome?

  private let sync = HealthBodySync.shared

  private enum Outcome {
    case imported(Int)
    case failed(String)
  }

  var body: some View {
    Section {
      Text(NSLocalizedString("Health.Description", comment: "Health import description"))
      Toggle(
        NSLocalizedString("Import from Health", comment: "Health import toggle"),
        isOn: Binding(get: { isEnabled }, set: change)
      )
      .disabled(isWorking)
    } header: {
      Text(NSLocalizedString("Body Composition", comment: "Body composition section"))
    } footer: {
      footer
    }
  }

  @ViewBuilder
  private var footer: some View {
    if isWorking {
      HStack(spacing: 8) {
        ProgressView()
        Text(NSLocalizedString("Importing...", comment: "Health import progress"))
      }
    } else if let outcome {
      switch outcome {
      case .imported(let count) where count > 0:
        Text(
          String(
            format: NSLocalizedString("Imported %d measurements", comment: "Health import result"),
            count))
      case .imported:
        Text(NSLocalizedString("Health.NothingFound", comment: "Health import found nothing"))
      case .failed(let message):
        Text(message)
      }
    }
  }

  private func change(_ newValue: Bool) {
    guard newValue else {
      sync.disable()
      outcome = nil
      return
    }
    isWorking = true
    outcome = nil
    Task {
      do {
        outcome = .imported(try await sync.enable())
      } catch {
        sync.disable()
        outcome = .failed(error.localizedDescription)
      }
      isWorking = false
    }
  }
}

/// 消費カロリーを、その日に食べられる量へ反映するか。ふだんの消費もここで直す。
private struct ActivityCreditSection: View {
  @ObservedObject private var model = ActivityCreditModel.shared
  @State private var usualText = ""
  @FocusState private var isEditingUsual: Bool
  @State private var isWorking = false
  @State private var message: String?

  var body: some View {
    Section {
      Text(NSLocalizedString("Activity.Description", comment: "Activity credit description"))
      Toggle(
        NSLocalizedString("Add activity to calories left", comment: "Activity credit toggle"),
        isOn: Binding(get: { model.isEnabled }, set: change)
      )
      .disabled(isWorking)

      if model.isEnabled {
        HStack {
          Text(NSLocalizedString("Usual daily burn", comment: "Usual active energy"))
          Spacer()
          TextField("-", text: $usualText)
            .keyboardType(.numberPad)
            .focused($isEditingUsual)
            .multilineTextAlignment(.trailing)
            .monospacedDigit()
            .frame(maxWidth: 80)
            .accessibilityLabel(NSLocalizedString("Usual daily burn", comment: "Usual active energy"))
          Text("kcal")
            .foregroundStyle(.secondary)
        }
        Button(
          NSLocalizedString("Use the average of the last 4 weeks", comment: "Reset usual burn"),
          action: resetUsual
        )
        .disabled(isWorking)
      }
    } header: {
      Text(NSLocalizedString("Calories Burned", comment: "Activity credit section"))
    } footer: {
      VStack(alignment: .leading, spacing: 8) {
        if let message { Text(message) }
        if model.isEnabled {
          Text(NSLocalizedString("Activity.UsualNote", comment: "What the usual burn means"))
        }
      }
    }
    .onAppear(perform: showUsual)
    .onChange(of: model.usual) { showUsual() }
    .onChange(of: isEditingUsual) { _, isEditing in
      if !isEditing { commitUsual() }
    }
    .onDisappear(perform: commitUsual)
  }

  private func showUsual() {
    usualText = model.usual.map(NutritionFormatter.formatCalories) ?? ""
  }

  /// 入力を終えてから保存する。1文字ごとに保存すると、消している途中の「4」が残る。
  /// 空欄のまま終えたら、今の値に戻す
  private func commitUsual() {
    if model.isEnabled, let value = Double(usualText), value != model.usual {
      model.setUsual(value)
    }
    showUsual()
  }

  private func change(_ newValue: Bool) {
    message = nil
    guard newValue else {
      model.disable()
      return
    }
    run {
      switch try await model.enable() {
      case .ready: return nil
      case .tooFewDays:
        return NSLocalizedString("Activity.TooFewDays", comment: "Not enough days to average")
      case .nothing:
        return NSLocalizedString("Activity.NothingFound", comment: "No active energy readable")
      }
    }
  }

  private func resetUsual() {
    run {
      guard try await model.resetUsualToRecentAverage() else {
        return NSLocalizedString(
          "Activity.TooFewDaysForAverage", comment: "Not enough days to average on request")
      }
      // 平均が今の値と同じでも、書きかけの文字を平均に戻す
      showUsual()
      return nil
    }
  }

  private func run(_ work: @escaping () async throws -> String?) {
    isWorking = true
    Task {
      do {
        message = try await work()
      } catch {
        message = error.localizedDescription
      }
      isWorking = false
    }
  }
}
