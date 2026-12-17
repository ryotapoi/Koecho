import Foundation
import Testing

@testable import KoechoCore

@MainActor
struct ScriptSettingsTests {
  private func makeDefaults() -> UserDefaults {
    let suiteName = "test-\(UUID().uuidString)"
    return UserDefaults(suiteName: suiteName)!
  }

  private func makeEmptySettings() -> ScriptSettings {
    let settings = ScriptSettings(defaults: makeDefaults())
    settings.scripts = []
    return settings
  }

  @Test func defaultValues() {
    let settings = ScriptSettings(defaults: makeDefaults())
    #expect(settings.scripts == Script.defaultBuiltins)
    #expect(settings.scriptTimeout == 30.0)
    #expect(settings.autoRunScriptId == nil)
    #expect(settings.autoRunShortcutKey == nil)
    #expect(settings.autoRunScript == nil)
  }

  @Test func explicitUnregisteredFlagStillRegistersBuiltins() throws {
    let suite = "test-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(false, forKey: "builtinScriptsRegistered")

    let settings = ScriptSettings(defaults: defaults)
    #expect(settings.loadFailures.isEmpty)
    #expect(settings.scripts == Script.defaultBuiltins)
    #expect(defaults.object(forKey: "builtinScriptsRegistered") as? Bool == true)

    let reloaded = ScriptSettings(defaults: defaults)
    #expect(reloaded.loadFailures.isEmpty)
    #expect(reloaded.scripts == settings.scripts)
  }

  @Test func legacyDisplayRemainsUnsetAcrossAutomaticSave() throws {
    let defaults = makeDefaults()
    let id = UUID()
    let legacyJSON = """
      [{"id":"\(id.uuidString)","kind":"builtin","builtinFeature":"blockQuote"},
       {"id":"\(UUID().uuidString)","name":"Old","scriptPath":"cat","requiresPrompt":false}]
      """
    defaults.set(Data(legacyJSON.utf8), forKey: "scripts")
    defaults.set(true, forKey: "builtinScriptsRegistered")

    let settings = ScriptSettings(defaults: defaults)
    let reloaded = ScriptSettings(defaults: defaults)
    #expect(settings.scripts == reloaded.scripts)
    #expect(reloaded.scripts.allSatisfy { $0.display == nil })
    #expect(reloaded.scripts[0].id == id)
    #expect(reloaded.scripts[0].builtin?.feature == .blockQuote)
    #expect(reloaded.scripts[0].displayName.isEmpty)
    #expect(reloaded.scripts[1].displayName == "Old")
  }

  @Test func explicitDisplayRoundTripsIncludingEmptyElement() throws {
    let defaults = makeDefaults()
    let settings = ScriptSettings(defaults: defaults)
    var builtin = try #require(settings.scripts.first)
    let id = builtin.id
    builtin.display = .init(name: "", symbolName: "star")
    settings.updateScript(builtin)

    let reloaded = ScriptSettings(defaults: defaults)
    let saved = try #require(reloaded.scripts.first)
    #expect(saved.id == id)
    #expect(saved.builtin?.feature == .decreaseIndent)
    #expect(saved.display == .init(name: "", symbolName: "star"))
  }

  @Test func explicitDefaultDisplayRemainsExplicitAfterReload() throws {
    let defaults = makeDefaults()
    let settings = ScriptSettings(defaults: defaults)
    var builtin = try #require(settings.scripts.first)
    builtin.display = .init(name: "", symbolName: "decrease.indent")
    settings.updateScript(builtin)

    let reloaded = ScriptSettings(defaults: defaults)
    #expect(reloaded.scripts.first?.display == builtin.display)
  }

  @Test func registersBuiltinsOnceInFeatureOrder() {
    let defaults = makeDefaults()
    let first = ScriptSettings(defaults: defaults)
    let reloaded = ScriptSettings(defaults: defaults)

    #expect(first.scripts == Script.defaultBuiltins)
    #expect(reloaded.scripts == Script.defaultBuiltins)
    #expect(
      reloaded.scripts.map(\.builtin?.feature) == [.decreaseIndent, .increaseIndent, .blockQuote])
    #expect(reloaded.scripts.map(\.builtin?.indentationWidth) == [.two, .two, nil])
  }

  @Test func doesNotRestoreDeletedBuiltinAfterRegistration() {
    let defaults = makeDefaults()
    let settings = ScriptSettings(defaults: defaults)
    let deletedID = settings.scripts[0].id

    settings.deleteScript(id: deletedID)

    let reloaded = ScriptSettings(defaults: defaults)
    #expect(!reloaded.scripts.contains { $0.id == deletedID })
    #expect(reloaded.scripts.count == 2)
  }

  @Test func migratesLegacyCustomScriptsAndRetainsTheirFields() throws {
    let defaults = makeDefaults()
    let id = UUID()
    let legacyJSON = """
      [{
        "id": "\(id.uuidString)",
        "name": "Legacy",
        "scriptPath": "/usr/local/bin/legacy --flag",
        "shortcutKey": { "modifiers": ["control"], "character": "L" },
        "requiresPrompt": true
      }]
      """
    defaults.set(Data(legacyJSON.utf8), forKey: "scripts")

    let settings = ScriptSettings(defaults: defaults)
    let migrated = try #require(settings.scripts.first)

    #expect(migrated.kind == .custom)
    #expect(migrated.id == id)
    #expect(migrated.name == "Legacy")
    #expect(migrated.scriptPath == "/usr/local/bin/legacy --flag")
    #expect(migrated.shortcutKey == ShortcutKey(modifiers: [.control], character: "l")!)
    #expect(migrated.requiresPrompt)
    #expect(Array(settings.scripts.dropFirst()) == Script.defaultBuiltins)

    let reloaded = ScriptSettings(defaults: defaults)
    #expect(reloaded.scripts.first == migrated)
    #expect(Array(reloaded.scripts.dropFirst()) == Script.defaultBuiltins)
  }

  @Test func builtinRoundTripUsesFeatureContractAndKeepsPromptDisabled() {
    let defaults = makeDefaults()
    let settings = ScriptSettings(defaults: defaults)
    var builtin = Script.defaultBuiltins[0]
    builtin.name = "Edited"
    builtin.scriptPath = "/tmp/edited"
    builtin.requiresPrompt = true
    builtin.shortcutKey = ShortcutKey(modifiers: [.control], character: "d")!
    settings.scripts = [builtin]

    let reloaded = ScriptSettings(defaults: defaults)
    let decoded = reloaded.scripts[0]
    #expect(decoded.kind == .builtin)
    #expect(decoded.builtin?.feature == .decreaseIndent)
    #expect(decoded.builtin?.indentationWidth == .two)
    #expect(decoded.name == "Decrease Indent")
    #expect(decoded.scriptPath.isEmpty)
    #expect(!decoded.requiresPrompt)
    #expect(decoded.shortcutKey == ShortcutKey(modifiers: [.control], character: "d")!)
  }

  @Test func persistsScriptWithAllFields() {
    let defaults = makeDefaults()
    let script = Script(
      name: "Test Script",
      scriptPath: "/usr/local/bin/test.sh",
      shortcutKey: ShortcutKey(modifiers: [.control], character: "1")!,
      requiresPrompt: true
    )

    let settings = ScriptSettings(defaults: defaults)
    settings.scripts = [script]

    let reloaded = ScriptSettings(defaults: defaults)
    #expect(reloaded.scripts.count == 1)
    let loaded = reloaded.scripts[0]
    #expect(loaded.id == script.id)
    #expect(loaded.name == "Test Script")
    #expect(loaded.scriptPath == "/usr/local/bin/test.sh")
    #expect(loaded.shortcutKey == ShortcutKey(modifiers: [.control], character: "1")!)
    #expect(loaded.requiresPrompt == true)
  }

  @Test func corruptedScriptsRemainProtectedUntilExplicitReset() {
    let defaults = makeDefaults()
    let original = Data("invalid json".utf8)
    defaults.set(original, forKey: "scripts")

    let settings = ScriptSettings(defaults: defaults)
    #expect(settings.scripts.isEmpty)
    #expect(settings.isScriptsProtected)
    #expect(settings.loadFailures == [.scripts])
    #expect(defaults.object(forKey: "scripts") as? Data == original)
    #expect(defaults.object(forKey: "builtinScriptsRegistered") == nil)

    settings.scriptTimeout = 42
    settings.addScript(Script(name: "Ignored", scriptPath: "/bin/ignored"))
    settings.moveScripts(from: IndexSet(), to: 0)
    #expect(defaults.object(forKey: "scripts") as? Data == original)

    let reloaded = ScriptSettings(defaults: defaults)
    #expect(reloaded.isScriptsProtected)
    #expect(reloaded.scripts.isEmpty)
    #expect(defaults.object(forKey: "scripts") as? Data == original)
  }

  @Test func invalidScriptShortcutProtectsTheSavedList() throws {
    let suite = "test-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let json = """
      [{
        "id": "\(UUID().uuidString)",
        "name": "Script",
        "scriptPath": "cat",
        "requiresPrompt": false,
        "shortcutKey": { "modifiers": ["shift"], "character": "D" }
      }]
      """
    let original = Data(json.utf8)
    defaults.set(original, forKey: "scripts")

    let settings = Settings(defaults: defaults)
    #expect(settings.loadFailures == [.scripts])
    #expect(settings.script.isScriptsProtected)
    #expect(settings.script.scripts.isEmpty)
    settings.script.addScript(Script(name: "Ignored", scriptPath: "cat"))
    #expect(defaults.data(forKey: "scripts") == original)
  }

  @Test func resetScriptsDiscardsProtectedDataAndPreventsBuiltinReregistration() throws {
    let defaults = makeDefaults()
    defaults.set(Data("invalid json".utf8), forKey: "scripts")
    let id = UUID()
    defaults.set(id.uuidString, forKey: "autoRunScriptId")
    let settings = ScriptSettings(defaults: defaults)
    #expect(settings.autoRunScriptId == id)
    #expect(settings.autoRunScript == nil)
    #expect(defaults.string(forKey: "autoRunScriptId") == id.uuidString)

    settings.resetScripts()

    #expect(!settings.isScriptsProtected)
    #expect(settings.scripts.isEmpty)
    #expect(settings.autoRunScriptId == nil)
    #expect(defaults.object(forKey: "autoRunScriptId") == nil)
    #expect(defaults.bool(forKey: "builtinScriptsRegistered"))
    let data = try #require(defaults.data(forKey: "scripts"))
    #expect(try JSONDecoder().decode([Script].self, from: data).isEmpty)
    let reloaded = ScriptSettings(defaults: defaults)
    #expect(reloaded.scripts.isEmpty)
  }

  @Test func nonDataScriptsRemainProtectedWhenOtherSettingsChange() {
    let defaults = makeDefaults()
    let original = "not script data"
    defaults.set(original, forKey: "scripts")
    let settings = ScriptSettings(defaults: defaults)

    settings.autoRunScriptId = UUID()

    #expect(settings.isScriptsProtected)
    #expect(defaults.object(forKey: "scripts") as? String == original)
    #expect(defaults.string(forKey: "autoRunScriptId") != nil)
  }

  @Test func malformedScriptScalarsAreRecordedAndDefaulted() {
    let defaults = makeDefaults()
    defaults.set("not a timeout", forKey: "scriptTimeout")
    defaults.set("not a UUID", forKey: "autoRunScriptId")
    defaults.set("not shortcut data", forKey: "autoRunShortcut")

    let settings = ScriptSettings(defaults: defaults)

    #expect(settings.scriptTimeout == 30)
    #expect(settings.autoRunScriptId == nil)
    #expect(settings.autoRunShortcutKey == nil)
    #expect(settings.loadFailures == [.scriptTimeout, .autoRunScriptId, .autoRunShortcut])

    settings.scriptTimeout = 45
    let reloaded = ScriptSettings(defaults: defaults)
    #expect(reloaded.scriptTimeout == 45)
  }

  // MARK: - CRUD Methods

  @Test func allowsBuiltinFeatureConfigurationsAndCustomNameCollisions() {
    let settings = makeEmptySettings()
    let twoSpaces = Script(
      id: UUID(),
      builtin: BuiltinScript(feature: .increaseIndent, indentationWidth: .two)!
    )
    let fourSpaces = Script(
      id: UUID(),
      builtin: BuiltinScript(feature: .increaseIndent, indentationWidth: .four)!
    )
    let custom = Script(name: "Increase Indent (2 spaces)", scriptPath: "/bin/custom")

    settings.addScript(twoSpaces)
    settings.addScript(fourSpaces)
    settings.addScript(custom)

    #expect(settings.scripts == [twoSpaces, fourSpaces, custom])
  }

  @Test func rejectsOnlyExactDuplicateBuiltinConfiguration() {
    let settings = makeEmptySettings()
    let builtin = Script(
      id: UUID(),
      builtin: BuiltinScript(feature: .decreaseIndent, indentationWidth: .two)!,
      shortcutKey: ShortcutKey(modifiers: [.control], character: "d")!
    )
    let duplicate = Script(
      id: UUID(),
      builtin: BuiltinScript(feature: .decreaseIndent, indentationWidth: .two)!
    )

    settings.addScript(builtin)
    settings.addScript(duplicate)

    #expect(settings.scripts == [builtin])
  }

  @Test func bulkAssignmentPersistsOnlyTheFirstExactBuiltinConfiguration() {
    let defaults = makeDefaults()
    let settings = ScriptSettings(defaults: defaults)
    let first = Script(
      id: UUID(),
      builtin: BuiltinScript(feature: .decreaseIndent, indentationWidth: .two)!
    )
    let duplicate = Script(
      id: UUID(),
      builtin: BuiltinScript(feature: .decreaseIndent, indentationWidth: .two)!
    )
    let custom = Script(name: "Decrease Indent (2 spaces)", scriptPath: "/bin/custom")

    settings.scripts = [first, duplicate, custom]

    let reloaded = ScriptSettings(defaults: defaults)
    #expect(reloaded.scripts == [first, custom])
  }

  @Test func canReAddDeletedBuiltinThroughTheSharedAddAPI() {
    let defaults = makeDefaults()
    let settings = ScriptSettings(defaults: defaults)
    var deleted = settings.scripts[0]
    deleted.display = .init(name: "Previous", symbolName: "star")
    deleted.shortcutKey = ShortcutKey(modifiers: [.control], character: "d")!
    settings.updateScript(deleted)

    settings.deleteScript(id: deleted.id)
    let replacement = Script(id: UUID(), builtin: deleted.builtin!)
    settings.addScript(replacement)

    let reloaded = ScriptSettings(defaults: defaults)
    #expect(reloaded.scripts.count == Script.defaultBuiltins.count)
    #expect(reloaded.scripts.filter { $0.builtin == deleted.builtin }.count == 1)
    #expect(reloaded.scripts.last?.builtin == deleted.builtin)
    #expect(reloaded.scripts.last?.id == replacement.id)
    #expect(reloaded.scripts.last?.display == nil)
    #expect(reloaded.scripts.last?.displayName == "")
    #expect(reloaded.scripts.last?.shortcutKey == nil)
  }

  @Test func persistsBuiltinConfigurationAndCustomizationThroughEditing() {
    let defaults = makeDefaults()
    let settings = ScriptSettings(defaults: defaults)
    settings.scripts = []
    let script = Script(
      id: UUID(),
      builtin: BuiltinScript(feature: .increaseIndent, indentationWidth: .four)!,
      shortcutKey: ShortcutKey(modifiers: [.option], character: "i")!
    )

    settings.addScript(script)
    var edited = script
    edited.display = .init(name: "More indent", symbolName: "star")
    edited.shortcutKey = ShortcutKey(modifiers: [.control], character: "m")!
    settings.updateScript(edited)

    let reloaded = ScriptSettings(defaults: defaults)
    #expect(reloaded.scripts == [edited])
    #expect(reloaded.scripts[0].id == script.id)
    #expect(reloaded.scripts[0].builtin == script.builtin)
    #expect(reloaded.scripts[0].display == edited.display)
    #expect(reloaded.scripts[0].shortcutKey == edited.shortcutKey)
  }

  @Test func updateScript() {
    let settings = makeEmptySettings()
    var script = Script(name: "Original", scriptPath: "/bin/original")
    settings.addScript(script)

    script.name = "Updated"
    script.scriptPath = "/bin/updated"
    settings.updateScript(script)

    #expect(settings.scripts.count == 1)
    #expect(settings.scripts[0].name == "Updated")
    #expect(settings.scripts[0].scriptPath == "/bin/updated")
  }

  @Test func updateNonexistentScript() {
    let settings = makeEmptySettings()
    settings.addScript(Script(name: "Existing", scriptPath: "/bin/existing"))

    let nonexistent = Script(name: "Ghost", scriptPath: "/bin/ghost")
    settings.updateScript(nonexistent)

    #expect(settings.scripts.count == 1)
    #expect(settings.scripts[0].name == "Existing")
  }

  @Test func deleteNonexistentScript() {
    let settings = makeEmptySettings()
    settings.addScript(Script(name: "Safe", scriptPath: "/bin/safe"))

    settings.deleteScript(id: UUID())

    #expect(settings.scripts.count == 1)
    #expect(settings.scripts[0].name == "Safe")
  }

  @Test func clampsScriptTimeoutToOne() {
    let settings = makeEmptySettings()
    settings.scriptTimeout = 0
    #expect(settings.scriptTimeout == 1.0)

    settings.scriptTimeout = -5.0
    #expect(settings.scriptTimeout == 1.0)
  }

  @Test func moveScripts() {
    let settings = makeEmptySettings()
    let a = Script(name: "A", scriptPath: "/bin/a")
    let b = Script(name: "B", scriptPath: "/bin/b")
    let c = Script(name: "C", scriptPath: "/bin/c")
    settings.scripts = [a, b, c]

    settings.moveScripts(from: IndexSet(integer: 2), to: 0)

    #expect(settings.scripts[0].name == "C")
    #expect(settings.scripts[1].name == "A")
    #expect(settings.scripts[2].name == "B")
  }

  @Test func addScriptPersists() {
    let defaults = makeDefaults()
    let settings = ScriptSettings(defaults: defaults)
    settings.scripts = []
    let script = Script(name: "Persistent", scriptPath: "/bin/persist")

    settings.addScript(script)
    #expect(settings.scripts == [script])

    let reloaded = ScriptSettings(defaults: defaults)
    #expect(reloaded.scripts.count == 1)
    #expect(reloaded.scripts[0].id == script.id)
    #expect(reloaded.scripts[0].name == "Persistent")
  }

  @Test func deleteScriptPersists() {
    let defaults = makeDefaults()
    let settings = ScriptSettings(defaults: defaults)
    settings.scripts = []
    let script = Script(name: "Temporary", scriptPath: "/bin/temp")
    settings.addScript(script)
    settings.deleteScript(id: script.id)
    #expect(settings.scripts.isEmpty)

    let reloaded = ScriptSettings(defaults: defaults)
    #expect(reloaded.scripts.isEmpty)
  }

  // MARK: - Auto-Run Script

  @Test func requiringPromptClearsAutoRunSelectionUntilReselected() throws {
    let suite = "test-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = ScriptSettings(defaults: defaults)
    var selected = Script(name: "Selected", scriptPath: "cat")
    var other = Script(name: "Other", scriptPath: "cat")
    settings.scripts = [selected, other]
    settings.autoRunScriptId = selected.id
    try #require(settings.autoRunScript == selected)

    other.requiresPrompt = true
    settings.updateScript(other)
    #expect(settings.autoRunScript == selected)
    other.requiresPrompt = false
    settings.updateScript(other)

    selected.name = "Renamed"
    settings.updateScript(selected)
    #expect(settings.autoRunScript == selected)

    selected.requiresPrompt = true
    settings.updateScript(selected)
    #expect(settings.autoRunScript == nil)
    #expect(settings.autoRunScriptId == nil)
    #expect(settings.eligibleAutoRunScripts == [other])
    #expect(defaults.object(forKey: "autoRunScriptId") == nil)

    selected.requiresPrompt = false
    settings.updateScript(selected)
    #expect(settings.autoRunScript == nil)
    let reloaded = ScriptSettings(defaults: defaults)
    #expect(reloaded.autoRunScriptId == nil)
    #expect(reloaded.autoRunScript == nil)

    reloaded.autoRunScriptId = selected.id
    #expect(reloaded.autoRunScript == selected)
  }

  @Test func autoRunScriptIdPersistence() {
    let defaults = makeDefaults()
    let script = Script(name: "Auto", scriptPath: "cat")

    let settings = ScriptSettings(defaults: defaults)
    settings.addScript(script)
    settings.autoRunScriptId = script.id

    #expect(defaults.string(forKey: "autoRunScriptId") == script.id.uuidString)
    let reloaded = ScriptSettings(defaults: defaults)
    #expect(reloaded.autoRunScriptId == script.id)
    #expect(reloaded.autoRunScript == script)
  }

  @Test func autoRunScriptIdNilPersistence() {
    let defaults = makeDefaults()
    let script = Script(name: "Auto", scriptPath: "cat")

    let settings = ScriptSettings(defaults: defaults)
    settings.addScript(script)
    settings.autoRunScriptId = script.id
    settings.autoRunScriptId = nil

    #expect(defaults.object(forKey: "autoRunScriptId") == nil)
    let reloaded = ScriptSettings(defaults: defaults)
    #expect(reloaded.autoRunScriptId == nil)
  }

  @Test func clearsPreviouslySavedAutoRunSelectionForPromptScript() throws {
    let suite = "test-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let selected = Script(name: "Prompt", scriptPath: "cat", requiresPrompt: true)
    let other = Script(name: "Other", scriptPath: "cat")
    defaults.set(try JSONEncoder().encode([selected, other]), forKey: "scripts")
    defaults.set(true, forKey: "builtinScriptsRegistered")
    defaults.set(selected.id.uuidString, forKey: "autoRunScriptId")

    let settings = ScriptSettings(defaults: defaults)

    #expect(settings.scripts == [selected, other])
    #expect(settings.eligibleAutoRunScripts == [other])
    #expect(settings.loadFailures.isEmpty)
    #expect(settings.autoRunScriptId == nil)
    #expect(settings.autoRunScript == nil)
    #expect(defaults.object(forKey: "autoRunScriptId") == nil)
  }

  @Test func replacingScriptListClearsSelectionForRemovedScript() throws {
    let suite = "test-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = ScriptSettings(defaults: defaults)
    let script = Script(name: "Auto", scriptPath: "cat")
    settings.scripts = [script]
    settings.autoRunScriptId = script.id

    settings.scripts = []
    #expect(settings.autoRunScriptId == nil)
    settings.addScript(script)
    #expect(settings.autoRunScript == nil)
  }

  // MARK: - Eligible Auto-Run Scripts

  @Test func eligibleAutoRunScriptsFiltersMixed() {
    let settings = makeEmptySettings()
    let prompt = Script(name: "Prompt", scriptPath: "/bin/echo", requiresPrompt: true)
    let normal = Script(name: "Normal", scriptPath: "/bin/echo")
    settings.scripts = [prompt, normal]
    #expect(settings.eligibleAutoRunScripts.count == 1)
    #expect(settings.eligibleAutoRunScripts[0].id == normal.id)
  }

  @Test func autoRunScriptFiltersRequiresPrompt() {
    let settings = makeEmptySettings()
    let promptScript = Script(name: "Prompt", scriptPath: "/bin/echo", requiresPrompt: true)
    let normalScript = Script(name: "Normal", scriptPath: "/bin/echo")
    settings.scripts = [promptScript, normalScript]

    settings.autoRunScriptId = promptScript.id
    #expect(settings.autoRunScriptId == nil)
    #expect(settings.autoRunScript == nil)

    settings.autoRunScriptId = normalScript.id
    #expect(settings.autoRunScript?.id == normalScript.id)
  }

  @Test func builtinScriptsAreNeverEligibleForAutoRun() {
    let settings = ScriptSettings(defaults: makeDefaults())
    let builtin = settings.scripts[0]

    #expect(settings.eligibleAutoRunScripts.isEmpty)
    settings.autoRunScriptId = builtin.id
    #expect(settings.autoRunScriptId == nil)
    #expect(settings.autoRunScript == nil)
  }

  @Test func deleteScriptClearsAutoRunScriptId() {
    let settings = makeEmptySettings()
    let script = Script(name: "Test", scriptPath: "/bin/echo")
    settings.scripts = [script]
    settings.autoRunScriptId = script.id

    settings.deleteScript(id: script.id)

    #expect(settings.autoRunScriptId == nil)
  }

  @Test func autoRunShortcutKeyPersistence() {
    let defaults = makeDefaults()
    let shortcut = ShortcutKey(modifiers: [.control, .shift], character: "a")!

    let settings = ScriptSettings(defaults: defaults)
    settings.autoRunShortcutKey = shortcut

    let reloaded = ScriptSettings(defaults: defaults)
    #expect(reloaded.autoRunShortcutKey == shortcut)
  }

  @Test func autoRunShortcutKeyNilPersistence() {
    let defaults = makeDefaults()

    let settings = ScriptSettings(defaults: defaults)
    settings.autoRunShortcutKey = ShortcutKey(modifiers: [.control], character: "a")!
    settings.autoRunShortcutKey = nil

    let reloaded = ScriptSettings(defaults: defaults)
    #expect(reloaded.autoRunShortcutKey == nil)
  }

  @Test func emptyAutoRunShortcutDataRemainsDisabled() {
    let defaults = makeDefaults()
    defaults.set(Data(), forKey: "autoRunShortcut")

    let settings = ScriptSettings(defaults: defaults)

    #expect(settings.autoRunShortcutKey == nil)
  }

  @Test(arguments: ["invalid json", #"{"modifiers":["shift"],"character":"A"}"#])
  func corruptAutoRunShortcutDataFallsBackToNil(_ json: String) throws {
    let suite = "test-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(Data(json.utf8), forKey: "autoRunShortcut")

    let settings = ScriptSettings(defaults: defaults)

    #expect(settings.autoRunShortcutKey == nil)
    #expect(settings.loadFailures == [.autoRunShortcut])
    #expect(defaults.data(forKey: "autoRunShortcut") == Data())
  }

  @Test func clampsPersistedScriptTimeout() {
    let defaults = makeDefaults()
    defaults.set(-5.0, forKey: "scriptTimeout")

    let settings = ScriptSettings(defaults: defaults)
    #expect(settings.scriptTimeout == 1.0)
  }
}
