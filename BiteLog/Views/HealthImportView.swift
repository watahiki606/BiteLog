import SwiftUI

/// InBody がヘルスケアに書いた体組成を、BiteLog に取り込むかを選ぶ画面。
///
/// 切り替えを入れた人だけが対象で、入れていない人の記録は何も変わらない。
/// ヘルスケアは読み取りの許可が下りたかを教えないので、取り込めなかったときは
/// 理由を決めつけず、確かめる場所を伝える。
struct HealthImportView: View {
  @AppStorage(HealthBodySync.enabledKey) private var isEnabled = false
  @State private var isWorking = false
  @State private var outcome: Outcome?

  private let sync = HealthBodySync.shared

  private enum Outcome {
    case imported(Int)
    case failed(String)
  }

  var body: some View {
    Form {
      Section {
        Text(NSLocalizedString("Health.Description", comment: "Health import description"))
        Toggle(
          NSLocalizedString("Import from Health", comment: "Health import toggle"),
          isOn: Binding(get: { isEnabled }, set: change)
        )
        .disabled(isWorking)
      } footer: {
        footer
      }
    }
    .navigationTitle(NSLocalizedString("Health", comment: "Health import screen title"))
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
