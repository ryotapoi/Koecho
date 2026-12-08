import Foundation
import KoechoCore

struct InputPanelShortcutConflict: Identifiable, Equatable {
  enum Action: Equatable {
    case autoRunCycle
    case replaceSelection
    case replaceAll
    case script(id: UUID, position: Int, name: String)
    case nextLanguage
    case voiceInput
    case nextReplacementCandidate
    case previousReplacementCandidate
  }

  let key: ShortcutKey
  let actions: [Action]
  var id: ShortcutKey { key }

  func containsScript(_ id: UUID) -> Bool {
    actions.contains { action in
      guard case .script(let scriptID, _, _) = action else { return false }
      return scriptID == id
    }
  }
}

extension KoechoCore.Settings {
  var inputPanelShortcutConflicts: [InputPanelShortcutConflict] {
    typealias Action = InputPanelShortcutConflict.Action
    typealias Assignment = (key: ShortcutKey?, action: Action)

    let assignmentsInHandlingOrder: [Assignment] =
      [
        (script.autoRunShortcutKey, .autoRunCycle),
        (replacement.replacementShortcutKey, .replaceSelection),
        (replacement.replacementAllShortcutKey, .replaceAll),
      ]
      + script.scripts.enumerated().map { index, script in
        (script.shortcutKey, .script(id: script.id, position: index + 1, name: script.displayName))
      } + [
        (voiceInput.nextLanguageShortcutKey, .nextLanguage),
        (voiceInput.voiceInputShortcutKey, .voiceInput),
        (replacement.nextReplacementCandidateShortcutKey, .nextReplacementCandidate),
        (replacement.previousReplacementCandidateShortcutKey, .previousReplacementCandidate),
      ]

    var actionsByKey: [ShortcutKey: [Action]] = [:]
    for (key, action) in assignmentsInHandlingOrder {
      if let key { actionsByKey[key, default: []].append(action) }
    }
    return actionsByKey.compactMap { key, actions in
      actions.count > 1 ? InputPanelShortcutConflict(key: key, actions: actions) : nil
    }
    .sorted { $0.key.displayName < $1.key.displayName }
  }
}
