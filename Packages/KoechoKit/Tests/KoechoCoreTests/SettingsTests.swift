import Foundation
import Testing

@testable import KoechoCore

@MainActor
struct SettingsTests {

  @Test @MainActor func aggregatesLoadFailuresInStableKeyOrder() {
    let defaults = UserDefaults(suiteName: "test-\(UUID().uuidString)")!
    defaults.set(Data("invalid json".utf8), forKey: "scripts")
    defaults.set("not a boolean", forKey: "isAutoReplacementEnabled")
    defaults.set(Data("invalid json".utf8), forKey: "replacementRules")

    let settings = Settings(defaults: defaults)

    #expect(settings.orderedLoadFailures == [.scripts, .replacementRules, .isAutoReplacementEnabled])
  }
  @Test func reportsUnreadableSingleValuesAndPersistsRecovery() throws {
    let suite = "test-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.setPersistentDomain([
      "pasteDelay": true,
      "pinsApplicationAtInputStart": 1,
      "isHistoryEnabled": 0,
      "hotkeyConfig": Data([0xff]),
      "isVolumeDuckingEnabled": 1,
      "volumeDuckingLevel": Double.infinity,
      "scriptTimeout": Double.nan,
      "isAutoReplacementEnabled": 1,
      "voiceInputMode": "unknown",
      "speechAnalyzerLocale": 123,
      "audioInputDeviceUID": 123,
      "audioInputDeviceName": 123,
    ], forName: suite)

    let settings = Settings(defaults: defaults)

    #expect(settings.loadFailures.map(\.rawValue).sorted() == [
      "audioInputDeviceName", "audioInputDeviceUID", "hotkeyConfig", "isAutoReplacementEnabled",
      "isHistoryEnabled", "isVolumeDuckingEnabled", "pasteDelay", "pinsApplicationAtInputStart",
      "scriptTimeout", "speechAnalyzerLocale", "voiceInputMode", "volumeDuckingLevel",
    ])

    let reloaded = Settings(defaults: defaults)
    #expect(reloaded.loadFailures.isEmpty)
    #expect(reloaded.paste.pasteDelay == 2)
    #expect(!reloaded.paste.pinsApplicationAtInputStart)
    #expect(reloaded.history.isHistoryEnabled)
    #expect(reloaded.hotkey.hotkeyConfig == .default)
    #expect(!reloaded.volumeDucking.isVolumeDuckingEnabled)
    #expect(reloaded.volumeDucking.volumeDuckingLevel == 0.05)
    #expect(reloaded.script.scriptTimeout == 30)
    #expect(!reloaded.replacement.isAutoReplacementEnabled)
    #expect(reloaded.voiceInput.isVoiceInputEnabled)
    #expect(reloaded.voiceInput.speechAnalyzerLocale == VoiceInputSettings.systemSpeechAnalyzerLocale())
    #expect(reloaded.voiceInput.audioInputDeviceUID == nil)
    #expect(reloaded.voiceInput.audioInputDeviceName == nil)
  }

  @Test(arguments: ["off", "on", "dictation", "speechAnalyzer"])
  func acceptsStoredValuesAndLegacyVoiceModes(mode: String) throws {
    let suite = "test-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.setPersistentDomain([
      "voiceInputMode": mode,
      "voiceInputShortcut": Data(),
      "nextLanguageShortcut": Data(),
      "pasteDelay": 3,
      "scriptTimeout": Float(-1),
      "isAutoReplacementEnabled": true,
      "historyMaxCount": 325.0,
      "historyRetentionDays": -1,
      "volumeDuckingLevel": 0.333333333333,
      "audioInputDeviceUID": "disconnected",
      "audioInputDeviceName": "Disconnected Microphone",
    ], forName: suite)

    let settings = Settings(defaults: defaults)
    #expect(settings.loadFailures.isEmpty)
    #expect(settings.voiceInput.isVoiceInputEnabled == (mode != "off"))
    #expect(settings.voiceInput.voiceInputShortcutKey == nil)
    #expect(settings.voiceInput.nextLanguageShortcutKey == nil)
    #expect(settings.voiceInput.audioInputDeviceUID == "disconnected")
    #expect(settings.voiceInput.audioInputDeviceName == "Disconnected Microphone")
    #expect(settings.paste.pasteDelay == 3)
    #expect(settings.script.scriptTimeout == 1)
    #expect(settings.replacement.isAutoReplacementEnabled)
    #expect(settings.history.historyMaxCount == 325)
    #expect(settings.history.historyRetentionDays == 1)
    #expect(settings.volumeDucking.volumeDuckingLevel == Float(0.333333333333))
  }

  @Test func detectsWrongTypesForLegacySettingsAndRepairsThem() throws {
    let suite = "test-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(false, forKey: "voiceInputMode")
    defaults.set("invalid", forKey: "hotkeyConfig")

    let settings = Settings(defaults: defaults)
    #expect(settings.loadFailures == [.voiceInputMode, .hotkeyConfig])
    #expect(settings.voiceInput.isVoiceInputEnabled)
    #expect(settings.hotkey.hotkeyConfig == .default)
    #expect(Settings(defaults: defaults).loadFailures.isEmpty)
  }

  private func makeDefaults() -> UserDefaults {
    let suiteName = "test-\(UUID().uuidString)"
    return UserDefaults(suiteName: suiteName)!
  }

  @Test func roundTripViaSubSettings() {
    let defaults = makeDefaults()

    let settings = Settings(defaults: defaults)
    settings.paste.pasteDelay = 5.0
    settings.script.scriptTimeout = 60.0
    settings.history.isHistoryEnabled = false
    settings.volumeDucking.isVolumeDuckingEnabled = true

    let reloaded = Settings(defaults: defaults)
    #expect(reloaded.paste.pasteDelay == 5.0)
    #expect(reloaded.script.scriptTimeout == 60.0)
    #expect(reloaded.history.isHistoryEnabled == false)
    #expect(reloaded.volumeDucking.isVolumeDuckingEnabled == true)
  }

  @Test func subSettingsShareSameDefaults() {
    let defaults = makeDefaults()
    let settings = Settings(defaults: defaults)

    settings.script.addScript(Script(name: "Test", scriptPath: "/bin/test"))
    settings.replacement.addReplacementRule(ReplacementRule(pattern: "a", replacement: "b"))

    let reloaded = Settings(defaults: defaults)
    #expect(reloaded.script.scripts.count == Script.defaultBuiltins.count + 1)
    #expect(reloaded.script.scripts.last?.name == "Test")
    #expect(reloaded.replacement.replacementRules.count == 1)
  }
}
