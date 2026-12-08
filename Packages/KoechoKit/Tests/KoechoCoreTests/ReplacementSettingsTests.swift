import Foundation
import Testing

@testable import KoechoCore

@MainActor
struct ReplacementSettingsTests {
  private func makeDefaults() -> UserDefaults {
    let suiteName = "test-\(UUID().uuidString)"
    return UserDefaults(suiteName: suiteName)!
  }

  @Test func wholeDocumentShortcutPersistsIndependently() throws {
    let suite = "test-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let local = ShortcutKey(modifiers: [.command], character: "x")!
    let savedLocal = try ShortcutKey.encodeOptional(local)
    defaults.set(savedLocal, forKey: "replacementShortcut")
    let settings = ReplacementSettings(defaults: defaults)
    #expect(settings.replacementShortcutKey == local)
    let persistedLocal = try #require(defaults.data(forKey: "replacementShortcut"))
    #expect(try JSONDecoder().decode(ShortcutKey.self, from: persistedLocal) == local)
    #expect(settings.replacementAllShortcutKey == ShortcutKey(modifiers: [.command, .shift], character: "r")!)
    let all = ShortcutKey(modifiers: [.control], character: "g")!
    settings.replacementAllShortcutKey = all
    #expect(ReplacementSettings(defaults: defaults).replacementAllShortcutKey == all)
    settings.replacementShortcutKey = nil
    #expect(ReplacementSettings(defaults: defaults).replacementAllShortcutKey == all)
    settings.replacementAllShortcutKey = nil
    #expect(defaults.data(forKey: "replacementShortcut") == Data())
    #expect(defaults.data(forKey: "replacementAllShortcut") == Data())
    let disabled = ReplacementSettings(defaults: defaults)
    #expect(disabled.replacementShortcutKey == nil)
    #expect(disabled.replacementAllShortcutKey == nil)
    #expect(disabled.loadFailures.isEmpty)
  }

  @Test(arguments: [true, false])
  func invalidWholeDocumentShortcutReportsFailureAndRestoresDefault(isData: Bool) {
    let suite = "test-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    if isData { defaults.set(Data("invalid json".utf8), forKey: "replacementAllShortcut") }
    else { defaults.set("invalid type", forKey: "replacementAllShortcut") }
    let settings = ReplacementSettings(defaults: defaults)
    #expect(settings.replacementAllShortcutKey == ShortcutKey(modifiers: [.command, .shift], character: "r")!)
    #expect(settings.loadFailures == [.replacementAllShortcut])
    #expect(ReplacementSettings(defaults: defaults).loadFailures.isEmpty)
  }

  @Test func invalidShortcutValuesReportFailuresAndRestoreDefaults() throws {
    let suite = "test-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let multipleCharacters = Data(#"{"modifiers":["command"],"character":"AB"}"#.utf8)
    let shiftOnly = Data(#"{"modifiers":["shift"],"character":"G"}"#.utf8)
    defaults.set(multipleCharacters, forKey: "replacementShortcut")
    defaults.set(shiftOnly, forKey: "previousReplacementCandidateShortcut")

    let settings = Settings(defaults: defaults)
    #expect(settings.loadFailures == [.replacementShortcut, .previousReplacementCandidateShortcut])
    #expect(settings.replacement.replacementShortcutKey?.displayName == "⌘R")
    #expect(settings.replacement.previousReplacementCandidateShortcutKey?.displayName == "⇧⌘G")

    let reloaded = Settings(defaults: defaults)
    #expect(reloaded.loadFailures.isEmpty)
    #expect(reloaded.replacement.replacementShortcutKey?.displayName == "⌘R")
    #expect(reloaded.replacement.previousReplacementCandidateShortcutKey?.displayName == "⇧⌘G")
  }

  @Test func defaultReplacementRulesEmpty() {
    let settings = ReplacementSettings(defaults: makeDefaults())
    #expect(settings.replacementRules.isEmpty)
  }

  @Test func candidateNavigationShortcutsPersistIndependently() {
    let suite = "test-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = ReplacementSettings(defaults: defaults)
    #expect(settings.nextReplacementCandidateShortcutKey == ShortcutKey(modifiers: [.command], character: "g")!)
    #expect(settings.previousReplacementCandidateShortcutKey ==
      ShortcutKey(modifiers: [.command, .shift], character: "g")!)
    let customNext = ShortcutKey(modifiers: [.control], character: "j")!
    let customPrevious = ShortcutKey(modifiers: [.control], character: "k")!
    settings.nextReplacementCandidateShortcutKey = customNext
    settings.previousReplacementCandidateShortcutKey = customPrevious
    let reloaded = ReplacementSettings(defaults: defaults)
    #expect(reloaded.nextReplacementCandidateShortcutKey == customNext)
    #expect(reloaded.previousReplacementCandidateShortcutKey == customPrevious)
    reloaded.nextReplacementCandidateShortcutKey = nil
    let nextDisabled = ReplacementSettings(defaults: defaults)
    #expect(nextDisabled.nextReplacementCandidateShortcutKey == nil)
    #expect(nextDisabled.previousReplacementCandidateShortcutKey == customPrevious)
    nextDisabled.previousReplacementCandidateShortcutKey = nil
    let bothDisabled = ReplacementSettings(defaults: defaults)
    #expect(bothDisabled.nextReplacementCandidateShortcutKey == nil)
    #expect(bothDisabled.previousReplacementCandidateShortcutKey == nil)
    #expect(bothDisabled.loadFailures.isEmpty)
  }

  @Test func corruptCandidateNavigationShortcutsReportFailureAndRestoreDefaults() {
    let suite = "test-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(Data("invalid json".utf8), forKey: "nextReplacementCandidateShortcut")
    defaults.set("invalid type", forKey: "previousReplacementCandidateShortcut")
    let settings = ReplacementSettings(defaults: defaults)
    #expect(settings.nextReplacementCandidateShortcutKey == ShortcutKey(modifiers: [.command], character: "g")!)
    #expect(settings.previousReplacementCandidateShortcutKey ==
      ShortcutKey(modifiers: [.command, .shift], character: "g")!)
    #expect(settings.loadFailures == [.nextReplacementCandidateShortcut, .previousReplacementCandidateShortcut])
    #expect(ReplacementSettings(defaults: defaults).loadFailures.isEmpty)
  }

  @Test func addReplacementRule() {
    let settings = ReplacementSettings(defaults: makeDefaults())
    let rule = ReplacementRule(pattern: "えーと", replacement: "")

    settings.addReplacementRule(rule)

    #expect(settings.replacementRules.count == 1)
    #expect(settings.replacementRules[0].id == rule.id)
  }

  @Test func updateReplacementRule() {
    let settings = ReplacementSettings(defaults: makeDefaults())
    var rule = ReplacementRule(pattern: "a", replacement: "b")
    settings.addReplacementRule(rule)

    rule.pattern = "c"
    settings.updateReplacementRule(rule)

    #expect(settings.replacementRules.count == 1)
    #expect(settings.replacementRules[0].pattern == "c")
  }

  @Test func updateNonexistentReplacementRule() {
    let settings = ReplacementSettings(defaults: makeDefaults())
    settings.addReplacementRule(ReplacementRule(pattern: "a"))

    let nonexistent = ReplacementRule(pattern: "b")
    settings.updateReplacementRule(nonexistent)

    #expect(settings.replacementRules.count == 1)
  }

  @Test func deleteReplacementRule() {
    let settings = ReplacementSettings(defaults: makeDefaults())
    let rule = ReplacementRule(pattern: "a")
    settings.addReplacementRule(rule)

    settings.deleteReplacementRule(id: rule.id)

    #expect(settings.replacementRules.isEmpty)
  }

  @Test func deleteNonexistentReplacementRule() {
    let settings = ReplacementSettings(defaults: makeDefaults())
    settings.addReplacementRule(ReplacementRule(pattern: "a"))

    settings.deleteReplacementRule(id: UUID())

    #expect(settings.replacementRules.count == 1)
  }

  @Test func moveReplacementRules() {
    let settings = ReplacementSettings(defaults: makeDefaults())
    let a = ReplacementRule(pattern: "a")
    let b = ReplacementRule(pattern: "b")
    let c = ReplacementRule(pattern: "c")
    settings.replacementRules = [a, b, c]

    settings.moveReplacementRules(from: IndexSet(integer: 2), to: 0)

    #expect(settings.replacementRules[0].pattern == "c")
    #expect(settings.replacementRules[1].pattern == "a")
    #expect(settings.replacementRules[2].pattern == "b")
  }

  @Test func persistsReplacementRules() {
    let defaults = makeDefaults()
    let rule = ReplacementRule(
      pattern: "foo",
      replacement: "bar",
      usesRegularExpression: true,
      matchesWholeWord: false
    )

    let settings = ReplacementSettings(defaults: defaults)
    settings.addReplacementRule(rule)

    let reloaded = ReplacementSettings(defaults: defaults)
    #expect(reloaded.replacementRules.count == 1)
    let loaded = reloaded.replacementRules[0]
    #expect(loaded.id == rule.id)
    #expect(loaded.pattern == "foo")
    #expect(loaded.replacement == "bar")
    #expect(loaded.usesRegularExpression == true)
    #expect(loaded.matchesWholeWord == false)
  }

  @Test func corruptedReplacementRulesRemainProtectedUntilExplicitReset() {
    let defaults = makeDefaults()
    let original = Data("invalid json".utf8)
    defaults.set(original, forKey: "replacementRules")

    let settings = ReplacementSettings(defaults: defaults)
    #expect(settings.replacementRules.isEmpty)
    #expect(settings.isReplacementRulesProtected)
    #expect(settings.loadFailures == [.replacementRules])
    #expect(defaults.object(forKey: "replacementRules") as? Data == original)

    settings.isAutoReplacementEnabled = false
    settings.addReplacementRule(ReplacementRule(pattern: "ignored"))
    settings.moveReplacementRules(from: IndexSet(), to: 0)
    #expect(defaults.object(forKey: "replacementRules") as? Data == original)

    let reloaded = ReplacementSettings(defaults: defaults)
    #expect(reloaded.isReplacementRulesProtected)
    #expect(reloaded.replacementRules.isEmpty)
    #expect(defaults.object(forKey: "replacementRules") as? Data == original)
  }

  @Test func duplicateRuleIDsProtectSavedRulesFromDeletion() throws {
    let suite = "test-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let first = ReplacementRule(pattern: "a", replacement: "one")
    let second = ReplacementRule(id: first.id, pattern: "b", replacement: "two")
    let original = try JSONEncoder().encode([first, second])
    defaults.set(original, forKey: "replacementRules")

    let settings = ReplacementSettings(defaults: defaults)
    #expect(settings.isReplacementRulesProtected)
    #expect(settings.loadFailures == [.replacementRules])
    #expect(settings.replacementRules.isEmpty)
    #expect(defaults.data(forKey: "replacementRules") == original)

    settings.deleteReplacementRule(id: first.id)
    #expect(defaults.data(forKey: "replacementRules") == original)

    let reloaded = ReplacementSettings(defaults: defaults)
    #expect(reloaded.isReplacementRulesProtected)
    #expect(reloaded.replacementRules.isEmpty)
    #expect(defaults.data(forKey: "replacementRules") == original)
  }

  @Test func loadsSavedRulesWithDistinctIDs() throws {
    let suite = "test-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let rules = [ReplacementRule(pattern: "a"), ReplacementRule(pattern: "b")]
    defaults.set(try JSONEncoder().encode(rules), forKey: "replacementRules")

    let settings = ReplacementSettings(defaults: defaults)
    #expect(!settings.isReplacementRulesProtected)
    #expect(settings.loadFailures.isEmpty)
    #expect(settings.replacementRules == rules)
  }

  @Test func resetReplacementRulesDiscardsProtectedData() throws {
    let defaults = makeDefaults()
    defaults.set(Data("invalid json".utf8), forKey: "replacementRules")
    let settings = ReplacementSettings(defaults: defaults)

    settings.resetReplacementRules()

    #expect(!settings.isReplacementRulesProtected)
    let data = try #require(defaults.data(forKey: "replacementRules"))
    #expect(try JSONDecoder().decode([ReplacementRule].self, from: data).isEmpty)
    let reloaded = ReplacementSettings(defaults: defaults)
    #expect(reloaded.replacementRules.isEmpty)
  }

  @Test func nonDataReplacementRulesRemainProtectedWhenOtherSettingsChange() {
    let defaults = makeDefaults()
    let original = "not rule data"
    defaults.set(original, forKey: "replacementRules")
    let settings = ReplacementSettings(defaults: defaults)

    settings.isAutoReplacementEnabled = false

    #expect(settings.isReplacementRulesProtected)
    #expect(defaults.object(forKey: "replacementRules") as? String == original)
    #expect(defaults.object(forKey: "isAutoReplacementEnabled") as? Bool == false)
  }

  @Test func malformedReplacementScalarsAreRecordedAndDefaulted() {
    let suiteName = "test-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }
    defaults.set("not shortcut data", forKey: "replacementShortcut")
    defaults.set("not a boolean", forKey: "isAutoReplacementEnabled")

    let settings = ReplacementSettings(defaults: defaults)

    #expect(settings.replacementShortcutKey == ShortcutKey(modifiers: [.command], character: "r")!)
    #expect(!settings.isAutoReplacementEnabled)
    #expect(settings.loadFailures == [.replacementShortcut, .isAutoReplacementEnabled])

    settings.isAutoReplacementEnabled = false
    let reloaded = ReplacementSettings(defaults: defaults)
    #expect(!reloaded.isAutoReplacementEnabled)
  }

  @Test func defaultReplacementShortcutKeys() {
    let suite = "test-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = ReplacementSettings(defaults: defaults)
    #expect(settings.replacementShortcutKey == ShortcutKey(modifiers: [.command], character: "r")!)
    #expect(settings.replacementAllShortcutKey == ShortcutKey(modifiers: [.command, .shift], character: "r")!)
    let reloaded = ReplacementSettings(defaults: defaults)
    #expect(reloaded.replacementShortcutKey == settings.replacementShortcutKey)
    #expect(reloaded.replacementAllShortcutKey == settings.replacementAllShortcutKey)
    #expect(reloaded.loadFailures.isEmpty)
  }

  @Test(arguments: [
    (#"{"modifiers":["control"],"character":"r"}"#,
     #"{"modifiers":["control","shift"],"character":"r"}"#),
    (#"{"character":"r","modifiers":["control"]}"#,
     #"{"character":"r","modifiers":["shift","control"]}"#),
  ])
  func savedControlShortcutsAreNotMigrated(localJSON: String, allJSON: String) throws {
    let suite = "test-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let local = ShortcutKey(modifiers: [.control], character: "r")!
    let all = ShortcutKey(modifiers: [.control, .shift], character: "r")!
    defaults.set(Data(localJSON.utf8), forKey: "replacementShortcut")
    defaults.set(Data(allJSON.utf8), forKey: "replacementAllShortcut")

    for _ in 0..<2 {
      let settings = ReplacementSettings(defaults: defaults)
      #expect(settings.replacementShortcutKey == local)
      #expect(settings.replacementAllShortcutKey == all)
      #expect(settings.loadFailures.isEmpty)
      let persistedLocal = try #require(defaults.data(forKey: "replacementShortcut"))
      let persistedAll = try #require(defaults.data(forKey: "replacementAllShortcut"))
      #expect(try JSONDecoder().decode(ShortcutKey.self, from: persistedLocal) == local)
      #expect(try JSONDecoder().decode(ShortcutKey.self, from: persistedAll) == all)
    }
  }

  @Test func emptyReplacementShortcutDataRemainsDisabled() {
    let defaults = makeDefaults()
    defaults.set(Data(), forKey: "replacementShortcut")

    let settings = ReplacementSettings(defaults: defaults)

    #expect(settings.replacementShortcutKey == nil)
  }

  @Test func corruptReplacementShortcutDataUsesDefault() {
    let suite = "test-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(Data("invalid json".utf8), forKey: "replacementShortcut")

    let settings = ReplacementSettings(defaults: defaults)

    #expect(settings.replacementShortcutKey == ShortcutKey(modifiers: [.command], character: "r")!)
  }

  @Test func defaultAutoReplacementDisabledWhenUnset() {
    let suiteName = "test-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }
    #expect(defaults.object(forKey: "isAutoReplacementEnabled") == nil)

    let settings = ReplacementSettings(defaults: defaults)

    #expect(!settings.isAutoReplacementEnabled)
    #expect(settings.loadFailures.isEmpty)
  }

  @Test(arguments: [true, false])
  func loadsSavedAutoReplacementEnabled(enabled: Bool) {
    let suiteName = "test-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }
    defaults.set(enabled, forKey: "isAutoReplacementEnabled")

    let settings = ReplacementSettings(defaults: defaults)

    #expect(settings.isAutoReplacementEnabled == enabled)
    #expect(settings.loadFailures.isEmpty)
  }

  @Test func persistsReplacementShortcutKey() {
    let defaults = makeDefaults()

    let settings = ReplacementSettings(defaults: defaults)
    settings.replacementShortcutKey = ShortcutKey(modifiers: [.command], character: "x")!

    let reloaded = ReplacementSettings(defaults: defaults)
    #expect(reloaded.replacementShortcutKey == ShortcutKey(modifiers: [.command], character: "x")!)
  }

  @Test func persistsNilReplacementShortcutKey() {
    let defaults = makeDefaults()

    let settings = ReplacementSettings(defaults: defaults)
    settings.replacementShortcutKey = nil

    let reloaded = ReplacementSettings(defaults: defaults)
    #expect(reloaded.replacementShortcutKey == nil)
  }

  @Test(arguments: [true, false])
  func persistsAutoReplacementEnabled(enabled: Bool) {
    let suiteName = "test-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let settings = ReplacementSettings(defaults: defaults)
    settings.isAutoReplacementEnabled = !enabled
    settings.isAutoReplacementEnabled = enabled

    let reloaded = ReplacementSettings(defaults: defaults)
    #expect(reloaded.isAutoReplacementEnabled == enabled)
  }

  // MARK: - Legacy format rejection

  @Test func doesNotMigrateLegacyFormatToPatterns() throws {
    let defaults = makeDefaults()
    let legacyJSON = """
      [{
          "id": "00000000-0000-0000-0000-000000000001",
          "pattern": "test",
          "replacement": "replaced",
          "usesRegularExpression": false,
          "matchesWholeWord": false
      }]
      """.data(using: .utf8)!
    defaults.set(legacyJSON, forKey: "replacementRules")

    let settings = ReplacementSettings(defaults: defaults)

    #expect(settings.replacementRules.isEmpty)
    #expect(settings.isReplacementRulesProtected)

    // Loading an unsupported format must retain its original bytes.
    let data = defaults.data(forKey: "replacementRules")!
    #expect(data == legacyJSON)
  }
}
