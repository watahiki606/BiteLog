import SwiftUI

/// ヘルスケアと何をやり取りするかを選ぶ画面。
///
/// 切り替えを入れた人だけが対象で、入れていない人の記録は何も変わらない。
/// ヘルスケアは読み取りの許可が下りたかを教えないので、読めなかったときは
/// 理由を決めつけず、確かめる場所を伝える。
struct HealthSettingsView: View {
  var body: some View {
    Form {
      BodyImportSection()
      BurnedEnergySection()
      NutritionWriteSection()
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

/// ヘルスケアの消費カロリーを、記録の画面に出すか。
private struct BurnedEnergySection: View {
  @ObservedObject private var model = BurnedEnergyModel.shared
  @State private var isWorking = false
  @State private var message: String?

  var body: some View {
    Section {
      Text(NSLocalizedString("BurnedEnergy.Description", comment: "Burned energy description"))
      Toggle(
        NSLocalizedString("Show calories burned", comment: "Burned energy toggle"),
        isOn: Binding(get: { model.isEnabled }, set: change)
      )
      .disabled(isWorking)
    } header: {
      Text(NSLocalizedString("Calories Burned", comment: "Burned energy section"))
    } footer: {
      if let message { Text(message) }
    }
  }

  private func change(_ newValue: Bool) {
    message = nil
    guard newValue else {
      model.disable()
      return
    }
    isWorking = true
    Task {
      do {
        if try await !model.enable() {
          message = NSLocalizedString(
            "BurnedEnergy.NothingFound", comment: "No burned energy readable")
        }
      } catch {
        message = error.localizedDescription
      }
      isWorking = false
    }
  }
}

/// 食事の記録の栄養を、ヘルスケアに書き込むか。
private struct NutritionWriteSection: View {
  @ObservedObject private var sync = HealthNutritionSync.shared
  /// 設定アプリで許可を変えて戻ってきたら、下の説明を出し直す
  @Environment(\.scenePhase) private var scenePhase
  @State private var isConfirmingOff = false
  @State private var message: String?

  var body: some View {
    Section {
      Text(NSLocalizedString("NutritionWrite.Description", comment: "Nutrition writing description"))
      Toggle(
        NSLocalizedString("Write to Health", comment: "Nutrition writing toggle"),
        isOn: Binding(get: { sync.range != nil }, set: change)
      )
      .disabled(sync.work != nil)
      .confirmationDialog(
        NSLocalizedString("NutritionWrite.Off.Title", comment: "Turning off nutrition writing"),
        isPresented: $isConfirmingOff, titleVisibility: .visible
      ) {
        Button(NSLocalizedString("Keep in Health", comment: "Keep written nutrition")) {
          sync.disable()
        }
        Button(
          NSLocalizedString("Delete from Health", comment: "Delete written nutrition"),
          role: .destructive
        ) {
          perform { try await sync.disableAndDelete() }
        }
        Button(NSLocalizedString("Cancel", comment: "Cancel button"), role: .cancel) {}
      }

      if sync.work == .writing || (sync.work == nil && sync.progress != nil) {
        ProgressView(value: sync.progress ?? 0) {
          Text(NSLocalizedString("Updating Health...", comment: "Nutrition writing progress"))
        }
      } else if sync.work == .deleting {
        HStack(spacing: 8) {
          ProgressView()
          Text(NSLocalizedString("Deleting from Health...", comment: "Nutrition deleting progress"))
        }
      } else if sync.isPermitted, sync.isIncomplete {
        Button(NSLocalizedString("Resume Writing", comment: "Continue nutrition writing")) {
          perform { try await sync.retry() }
        }
      } else if case .since = sync.range {
        Button(NSLocalizedString("Write past records too", comment: "Backfill nutrition")) {
          perform { try await sync.includePast() }
        }
      }
    } header: {
      Text(NSLocalizedString("Meal Nutrition", comment: "Nutrition writing section"))
    } footer: {
      if let message {
        Text(message)
      } else if let range = sync.range {
        Text(status(range))
          .id(scenePhase)
      }
    }
  }

  private func status(_ range: HealthNutritionSync.Range) -> String {
    guard sync.isPermitted else { return notAllowed }
    if sync.isIncomplete {
      return NSLocalizedString(
        "NutritionWrite.Status.Incomplete", comment: "Some records are not written yet")
    }
    switch range {
    case .all:
      return NSLocalizedString("NutritionWrite.Status.All", comment: "All records are written")
    case .since(let logDate):
      let day = LogItemDTO.day(fromLogDate: logDate) ?? Date()
      return String(
        format: NSLocalizedString(
          "NutritionWrite.Status.Since", comment: "Records since a day are written"),
        day.formatted(date: .long, time: .omitted))
    }
  }

  private var notAllowed: String {
    NSLocalizedString("NutritionWrite.NotAllowed", comment: "No write permission")
  }

  private func change(_ newValue: Bool) {
    message = nil
    guard newValue else {
      isConfirmingOff = true
      return
    }
    perform {
      if try await !sync.enable() {
        message = notAllowed
      }
    }
  }

  private func perform(_ work: @escaping () async throws -> Void) {
    message = nil
    Task {
      do {
        try await work()
      } catch {
        message = error.localizedDescription
      }
    }
  }
}
