import Foundation
import KoechoCore
import SwiftUI
import Testing

@testable import Koecho

@MainActor
@Suite(.failOnUnexpectedAppInput)
struct ReplacementRuleManagementViewTests {
  @Test func retainedBindingEditsSelectedRuleAcrossReordering() throws {
    let suite = "test-replacement-rule-binding-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = ReplacementSettings(defaults: defaults)
    var selected = ReplacementRule(pattern: "first", replacement: "original")
    let other = ReplacementRule(pattern: "second", replacement: "untouched")
    settings.replacementRules = [selected, other]
    let view = ReplacementRuleManagementView(settings: settings)
    let binding = try #require(view.ruleBinding(for: selected.id))
    let replacement = binding.replacement

    replacement.wrappedValue = "edited"
    selected.replacement = "edited"
    #expect(settings.replacementRules == [selected, other])

    settings.moveReplacementRules(from: IndexSet(integer: 0), to: 2)
    #expect(binding.wrappedValue == selected)
    #expect(replacement.wrappedValue == "edited")

    replacement.wrappedValue = "edited after move"
    selected.replacement = "edited after move"
    #expect(settings.replacementRules == [other, selected])
    #expect(ReplacementSettings(defaults: defaults).replacementRules == [other, selected])
  }

  @Test func retainedBindingIsSafeAfterDeletingLastRow() throws {
    let suite = "test-replacement-rule-binding-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = ReplacementSettings(defaults: defaults)
    let other = ReplacementRule(pattern: "first", replacement: "untouched")
    let selected = ReplacementRule(pattern: "last", replacement: "original")
    settings.replacementRules = [other, selected]
    let view = ReplacementRuleManagementView(settings: settings)
    let binding = try #require(view.ruleBinding(for: selected.id))
    let replacement = binding.replacement

    settings.deleteReplacementRule(id: selected.id)

    #expect(view.ruleBinding(for: selected.id) == nil)
    #expect(binding.wrappedValue == selected)
    #expect(replacement.wrappedValue == "original")
    replacement.wrappedValue = "delayed edit"
    #expect(settings.replacementRules == [other])
    #expect(ReplacementSettings(defaults: defaults).replacementRules == [other])
  }
}
