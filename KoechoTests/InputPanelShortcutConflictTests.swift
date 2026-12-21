import Foundation
import KoechoCore
import Testing

@testable import Koecho

@MainActor
@Suite(.failOnUnexpectedAppInput)
struct InputPanelShortcutConflictTests {
  @Test func restoredAssignmentsShowAllActionsInInputPanelHandlingOrder() throws {
    let suite = "test-shortcut-conflicts-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = Settings(defaults: defaults)
    let sharedKey = try #require(ShortcutKey(modifiers: [.control], character: "J"))
    let custom = Script(name: "Duplicate", scriptPath: "cat", shortcutKey: sharedKey)
    let builtin = Script(
      id: UUID(), builtin: try #require(BuiltinScript(feature: .blockQuote)),
      shortcutKey: sharedKey,
      display: .init(name: "Duplicate", symbolName: "")
    )
    settings.script.autoRunShortcutKey = sharedKey
    settings.replacement.replacementShortcutKey = sharedKey
    settings.replacement.replacementAllShortcutKey = sharedKey
    settings.script.scripts = [custom, builtin]
    settings.voiceInput.nextLanguageShortcutKey = sharedKey
    settings.voiceInput.voiceInputShortcutKey = sharedKey
    settings.replacement.nextReplacementCandidateShortcutKey = sharedKey
    settings.replacement.previousReplacementCandidateShortcutKey = sharedKey

    let restored = Settings(defaults: defaults)
    let conflict = try #require(restored.inputPanelShortcutConflicts.first)
    #expect(restored.inputPanelShortcutConflicts.count == 1)
    #expect(conflict.key == ShortcutKey(modifiers: [.control], character: "j"))
    #expect(
      conflict.actions == [
        .autoRunCycle, .replaceSelection, .replaceAll,
        .script(id: custom.id, position: 1, name: "Duplicate"),
        .script(id: builtin.id, position: 2, name: "Duplicate"),
        .nextLanguage, .voiceInput, .nextReplacementCandidate, .previousReplacementCandidate,
      ])
    #expect(conflict.containsScript(custom.id))
    #expect(conflict.containsScript(builtin.id))
  }

  @Test func editingAssignmentsUpdatesOnlyTheRemainingSharedKeys() throws {
    let suite = "test-shortcut-conflicts-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = Settings(defaults: defaults)
    let scriptKey = try #require(ShortcutKey(modifiers: [.control], character: "j"))
    let builtInKey = try #require(ShortcutKey(modifiers: [.command], character: "j"))
    let first = Script(name: "", scriptPath: "cat")
    let second = Script(name: "", scriptPath: "cat", shortcutKey: scriptKey)
    settings.script.scripts = [first, second]
    settings.replacement.replacementShortcutKey = builtInKey
    #expect(settings.inputPanelShortcutConflicts.isEmpty)

    settings.voiceInput.voiceInputShortcutKey = builtInKey
    var edited = first
    edited.shortcutKey = scriptKey
    settings.script.updateScript(edited)
    let conflicts = settings.inputPanelShortcutConflicts
    #expect(Set(conflicts.map(\.key)) == Set([builtInKey, scriptKey]))
    let scripts = try #require(conflicts.first { $0.containsScript(first.id) })
    #expect(
      scripts.actions == [
        .script(id: first.id, position: 1, name: ""),
        .script(id: second.id, position: 2, name: ""),
      ])

    settings.script.moveScripts(from: IndexSet(integer: 1), to: 0)
    let reordered = try #require(
      settings.inputPanelShortcutConflicts.first { $0.containsScript(first.id) })
    #expect(
      reordered.actions == [
        .script(id: second.id, position: 1, name: ""),
        .script(id: first.id, position: 2, name: ""),
      ])

    edited.shortcutKey = nil
    settings.script.updateScript(edited)
    #expect(
      settings.inputPanelShortcutConflicts == [
        InputPanelShortcutConflict(key: builtInKey, actions: [.replaceSelection, .voiceInput])
      ])
    settings.voiceInput.voiceInputShortcutKey = nil
    #expect(settings.inputPanelShortcutConflicts.isEmpty)
  }
}
