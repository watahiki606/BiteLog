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
      BurnedEnergySection()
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
