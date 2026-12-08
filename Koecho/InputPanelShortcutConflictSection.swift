import KoechoCore
import SwiftUI

struct InputPanelShortcutConflictSection: View {
  @Environment(\.locale) private var locale
  let conflicts: [InputPanelShortcutConflict]

  var body: some View {
    if !conflicts.isEmpty {
      Section("Shared Input Panel Shortcuts") {
        Text(
          "The input panel checks these actions in the order shown. The first action whose conditions are met receives the key."
        )
        .font(.callout)
        .foregroundStyle(.secondary)

        ForEach(conflicts) { conflict in
          VStack(alignment: .leading, spacing: 4) {
            Label(conflict.key.displayName, systemImage: "exclamationmark.triangle")
              .font(.headline)
            Text(conflict.actions.map(actionName).formatted(.list(type: .and).locale(locale)))
              .fixedSize(horizontal: false, vertical: true)
          }
          .accessibilityElement(children: .combine)
        }
      }
    }
  }

  private func actionName(_ action: InputPanelShortcutConflict.Action) -> String {
    var label = action.label
    label.locale = locale
    return String(localized: label)
  }
}

extension InputPanelShortcutConflict.Action {
  var label: LocalizedStringResource {
    switch self {
    case .autoRunCycle: "Auto-run cycle shortcut"
    case .replaceSelection: "Replacement shortcut"
    case .replaceAll: .replaceAllShortcut
    case .script(_, let position, let name):
      if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        LocalizedStringResource(
          "Script \(position)",
          comment: "An unnamed script. The number is its position in the Scripts list.")
      } else {
        LocalizedStringResource(
          "Script \(position): \(name)",
          comment:
            "A named script. The first value is its position in the Scripts list; the second is its display name."
        )
      }
    case .nextLanguage: "Switch to next language"
    case .voiceInput: "Voice input shortcut"
    case .nextReplacementCandidate: .nextReplacementCandidate
    case .previousReplacementCandidate: .previousReplacementCandidate
    }
  }
}
