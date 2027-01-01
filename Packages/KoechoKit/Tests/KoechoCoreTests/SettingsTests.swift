import CoreFoundation
import Foundation
import KoechoTestSupport
import Testing

@testable import KoechoCore

@MainActor
struct SettingsTests {

  @Test @MainActor func aggregatesLoadFailuresInStableKeyOrder() {
    let defaults = TemporaryDefaultsSuite().open()
    defaults.set(Data("invalid json".utf8), forKey: "scripts")
    defaults.set("not a boolean", forKey: "isAutoReplacementEnabled")
    defaults.set(Data("invalid json".utf8), forKey: "replacementRules")

    let settings = Settings(defaults: defaults)

    #expect(settings.orderedLoadFailures == [.scripts, .replacementRules, .isAutoReplacementEnabled])
  }
  @Test func reportsUnreadableSingleValuesAndPersistsRecovery() throws {
    let defaults = TemporaryDefaultsSuite().open(containing: [
      "pasteDelay": true,
      "pinsApplicationAtInputStart": 1,
      "isHistoryEnabled": 0,
      "hotkeyConfig": Data([0xff]),
      "isVolumeDuckingEnabled": 1,
      "volumeDuckingLevel": Double.infinity,
      "headsetDucking": "unknown",
      "keepsVolumeWhileMicrophoneInUse": 0,
      "scriptTimeout": Double.nan,
      "isAutoReplacementEnabled": 1,
      "voiceInputMode": "unknown",
      "speechAnalyzerLocale": 123,
      "audioInputDeviceUID": 123,
      "audioInputDeviceName": 123,
    ])

    let settings = Settings(defaults: defaults)

    #expect(settings.loadFailures.map(\.rawValue).sorted() == [
      "audioInputDeviceName", "audioInputDeviceUID", "headsetDucking", "hotkeyConfig", "isAutoReplacementEnabled",
      "isHistoryEnabled", "isVolumeDuckingEnabled",
      "keepsVolumeWhileMicrophoneInUse", "pasteDelay",
      "pinsApplicationAtInputStart",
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
    #expect(reloaded.volumeDucking.headsetDucking == .keep)
    #expect(reloaded.volumeDucking.keepsVolumeWhileMicrophoneInUse)
    #expect(reloaded.script.scriptTimeout == 30)
    #expect(!reloaded.replacement.isAutoReplacementEnabled)
    #expect(reloaded.voiceInput.isVoiceInputEnabled)
    #expect(reloaded.voiceInput.speechAnalyzerLocale == VoiceInputSettings.systemSpeechAnalyzerLocale())
    #expect(reloaded.voiceInput.audioInputDeviceUID == nil)
    #expect(reloaded.voiceInput.audioInputDeviceName == nil)
  }

  enum Corruption: CaseIterable {
    case wrongType
    case malformedJSON

    var stored: NSObject {
      switch self {
      case .wrongType: ["wrong type"] as NSArray
      case .malformedJSON: Data("[".utf8) as NSData
      }
    }
  }

  @Test(arguments: SettingsKey.allCases, Corruption.allCases)
  func unreadableSettingsAreReportedAndPreservedOrRepaired(key: SettingsKey, corruption: Corruption) throws {
    let defaults = TemporaryDefaultsSuite().open()
    let damagedValue = corruption.stored
    defaults.set(damagedValue, forKey: key.rawValue)
    if key == .builtinScriptsRegistered {
      defaults.set(Data("[]".utf8), forKey: SettingsKey.scripts.rawValue)
    }

    let settings = Settings(defaults: defaults)
    #expect(settings.orderedLoadFailures == [key])
    let retained: Bool
    switch key {
    case .scripts:
      settings.script.scriptTimeout = 31
      let script = Script(name: "Ignored", scriptPath: "/bin/cat")
      settings.script.addScript(script)
      #expect(settings.script.isScriptsProtected)
      #expect(settings.script.scripts.isEmpty)
      retained = true
    case .replacementRules:
      settings.replacement.isAutoReplacementEnabled = true
      #expect(!settings.replacement.addReplacementRule(ReplacementRule(pattern: "a", replacement: "b")))
      #expect(settings.replacement.isReplacementRulesProtected)
      #expect(settings.replacement.replacementRules.isEmpty)
      retained = true
    case .historyMaxCount:
      settings.history.historyRetentionDays = 7
      #expect(settings.history.historyMaxCount == nil)
      retained = true
    case .historyRetentionDays:
      settings.history.historyMaxCount = 50
      #expect(settings.history.historyRetentionDays == nil)
      retained = true
    default:
      try expectRecoveredValue(key, settings: settings, stored: defaults.object(forKey: key.rawValue))
      retained = false
    }

    if retained {
      #expect(defaults.object(forKey: key.rawValue) as? NSObject == damagedValue)
    }
    let reloaded = Settings(defaults: defaults)
    #expect(reloaded.orderedLoadFailures == (retained ? [key] : []))
    let stored = defaults.object(forKey: key.rawValue)
    switch key {
    case .scripts:
      #expect(reloaded.script.isScriptsProtected)
      #expect(reloaded.script.scripts.isEmpty)
    case .replacementRules:
      #expect(reloaded.replacement.isReplacementRulesProtected)
      #expect(reloaded.replacement.replacementRules.isEmpty)
    case .historyMaxCount:
      #expect(reloaded.history.historyMaxCount == nil)
      #expect(reloaded.history.historyRetentionDays == 7)
    case .historyRetentionDays:
      #expect(reloaded.history.historyRetentionDays == nil)
      #expect(reloaded.history.historyMaxCount == 50)
    default:
      try expectRecoveredValue(key, settings: reloaded, stored: stored)
    }
    if retained {
      #expect(stored as? NSObject == damagedValue)
    }
  }

  private func expectRecoveredValue(_ key: SettingsKey, settings: Settings, stored: Any?) throws {
    func expectStored(_ expected: NSObject) throws {
      let value = try #require(stored as? NSObject)
      #expect(value == expected)
      #expect(CFGetTypeID(value) == CFGetTypeID(expected))
    }

    func expectShortcut(_ shortcut: ShortcutKey?, fallback: ShortcutKey?) throws {
      #expect(shortcut == fallback)
      let data = try #require(stored as? Data)
      if fallback == nil {
        #expect(data.isEmpty)
      } else {
        #expect(try ShortcutKey.decodeOptional(from: data) == fallback)
      }
    }

    switch key {
    case .autoRunScriptId:
      #expect(settings.script.autoRunScriptId == nil)
      #expect(stored == nil)
    case .autoRunShortcut:
      try expectShortcut(settings.script.autoRunShortcutKey, fallback: nil)
    case .scriptTimeout:
      #expect(settings.script.scriptTimeout == 30)
      try expectStored(NSNumber(value: 30.0))
    case .replacementAllShortcut:
      try expectShortcut(settings.replacement.replacementAllShortcutKey, fallback: ShortcutKey(modifiers: [.command, .shift], character: "r"))
    case .replacementShortcut:
      try expectShortcut(settings.replacement.replacementShortcutKey, fallback: ShortcutKey(modifiers: [.command], character: "r"))
    case .nextReplacementCandidateShortcut:
      try expectShortcut(settings.replacement.nextReplacementCandidateShortcutKey, fallback: ShortcutKey(modifiers: [.command], character: "g"))
    case .previousReplacementCandidateShortcut:
      try expectShortcut(settings.replacement.previousReplacementCandidateShortcutKey, fallback: ShortcutKey(modifiers: [.command, .shift], character: "g"))
    case .isAutoReplacementEnabled:
      #expect(!settings.replacement.isAutoReplacementEnabled)
      try expectStored(NSNumber(value: false))
    case .nextLanguageShortcut:
      try expectShortcut(settings.voiceInput.nextLanguageShortcutKey, fallback: nil)
    case .voiceInputShortcut:
      try expectShortcut(settings.voiceInput.voiceInputShortcutKey, fallback: nil)
    case .pasteDelay:
      #expect(settings.paste.pasteDelay == 2)
      try expectStored(NSNumber(value: 2.0))
    case .pinsApplicationAtInputStart:
      #expect(!settings.paste.pinsApplicationAtInputStart)
      try expectStored(NSNumber(value: false))
    case .isHistoryEnabled:
      #expect(settings.history.isHistoryEnabled)
      try expectStored(NSNumber(value: true))
    case .hotkeyConfig:
      #expect(settings.hotkey.hotkeyConfig == .default)
      let data = try #require(stored as? Data)
      #expect(try JSONDecoder().decode(HotkeyConfig.self, from: data) == .default)
    case .isVolumeDuckingEnabled:
      #expect(!settings.volumeDucking.isVolumeDuckingEnabled)
      try expectStored(NSNumber(value: false))
    case .volumeDuckingLevel:
      #expect(settings.volumeDucking.volumeDuckingLevel == 0.05)
      try expectStored(NSNumber(value: Float(0.05)))
    case .headsetDucking:
      #expect(settings.volumeDucking.headsetDucking == .keep)
      try expectStored("keep" as NSString)
    case .keepsVolumeWhileMicrophoneInUse:
      #expect(settings.volumeDucking.keepsVolumeWhileMicrophoneInUse)
      try expectStored(NSNumber(value: true))
    case .voiceInputMode:
      #expect(settings.voiceInput.isVoiceInputEnabled)
      try expectStored("on" as NSString)
    case .speechAnalyzerLocale:
      let locale = VoiceInputSettings.systemSpeechAnalyzerLocale()
      #expect(settings.voiceInput.speechAnalyzerLocale == locale)
      try expectStored(locale as NSString)
    case .haasLookahead:
      #expect(settings.voiceInput.haasLookahead == .standard)
      try expectStored("standard" as NSString)
    case .audioInputDeviceUID:
      #expect(settings.voiceInput.audioInputDeviceUID == nil)
      #expect(stored == nil)
    case .audioInputDeviceName:
      #expect(settings.voiceInput.audioInputDeviceName == nil)
      #expect(stored == nil)
    case .builtinScriptsRegistered:
      #expect(settings.script.scripts.isEmpty)
      try expectStored(NSNumber(value: true))
    case .scripts, .replacementRules, .historyMaxCount, .historyRetentionDays:
      Issue.record("Expected retained data for \(key)")
    }
  }

  @Test(arguments: ["off", "on", "dictation", "speechAnalyzer"])
  func acceptsStoredValuesAndLegacyVoiceModes(mode: String) throws {
    let defaults = TemporaryDefaultsSuite().open(containing: [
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
    ])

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
    let defaults = TemporaryDefaultsSuite().open()
    defaults.set(false, forKey: "voiceInputMode")
    defaults.set("invalid", forKey: "hotkeyConfig")

    let settings = Settings(defaults: defaults)
    #expect(settings.loadFailures == [.voiceInputMode, .hotkeyConfig])
    #expect(settings.voiceInput.isVoiceInputEnabled)
    #expect(settings.hotkey.hotkeyConfig == .default)
    #expect(Settings(defaults: defaults).loadFailures.isEmpty)
  }

  private func makeDefaults() -> UserDefaults {
    TemporaryDefaultsSuite().open()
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
