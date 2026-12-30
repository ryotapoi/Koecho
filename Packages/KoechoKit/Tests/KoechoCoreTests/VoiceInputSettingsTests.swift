import Foundation
import KoechoTestSupport
import Testing

@testable import KoechoCore

@MainActor
struct VoiceInputSettingsTests {
  private func makeDefaults() -> UserDefaults {
    TemporaryDefaultsSuite().open()
  }

  @Test func voiceShortcutDefaultsToControlVAndRoundTripsClearing() {
    let defaults = TemporaryDefaultsSuite().open()
    let key = ShortcutKey(modifiers: [.control], character: "v")!
    let settings = VoiceInputSettings(defaults: defaults)
    #expect(settings.voiceInputShortcutKey == key)
    #expect(VoiceInputSettings(defaults: defaults).voiceInputShortcutKey == key)
    settings.voiceInputShortcutKey = nil
    #expect(VoiceInputSettings(defaults: defaults).voiceInputShortcutKey == nil)
  }

  @Test func savedVoiceShortcutIsPreserved() throws {
    let defaults = TemporaryDefaultsSuite().open()
    let key = ShortcutKey(modifiers: [.option], character: "s")!
    defaults.set(try ShortcutKey.encodeOptional(key), forKey: "voiceInputShortcut")
    #expect(VoiceInputSettings(defaults: defaults).voiceInputShortcutKey == key)
    #expect(VoiceInputSettings(defaults: defaults).voiceInputShortcutKey == key)
  }

  @Test func savedUppercaseVoiceShortcutMatchesCanonicalKey() throws {
    let defaults = TemporaryDefaultsSuite().open()
    let data = Data(#"{"modifiers":["option","shift"],"character":"S"}"#.utf8)
    defaults.set(data, forKey: "voiceInputShortcut")

    let settings = VoiceInputSettings(defaults: defaults)
    let shortcut = try #require(settings.voiceInputShortcutKey)
    #expect(shortcut.character == "s")
    #expect(shortcut.modifiers == [.option, .shift])
    #expect(settings.loadFailures.isEmpty)
  }

  @Test func savedUnassignedVoiceShortcutIsPreserved() {
    let defaults = TemporaryDefaultsSuite().open()
    defaults.set(Data(), forKey: "voiceInputShortcut")
    #expect(VoiceInputSettings(defaults: defaults).voiceInputShortcutKey == nil)
    #expect(VoiceInputSettings(defaults: defaults).voiceInputShortcutKey == nil)
  }

  @Test(arguments: [
    Data("invalid".utf8), Data(#"{"modifiers":["option"],"character":"SS"}"#.utf8), nil,
  ])
  func malformedVoiceShortcutIsReportedAndReset(_ invalidData: Data?) {
    let defaults = TemporaryDefaultsSuite().open()
    if let invalidData {
      defaults.set(invalidData, forKey: "voiceInputShortcut")
    } else {
      defaults.set("invalid", forKey: "voiceInputShortcut")
    }
    let settings = Settings(defaults: defaults)
    #expect(settings.voiceInput.voiceInputShortcutKey == nil)
    #expect(settings.loadFailures.contains(.voiceInputShortcut))
    #expect(defaults.data(forKey: "voiceInputShortcut") == Data())
  }

  @Test func nextLanguageShortcutDefaultsToUnassignedAndRoundTrips() {
    let defaults = TemporaryDefaultsSuite().open()
    let settings = VoiceInputSettings(defaults: defaults)
    #expect(settings.nextLanguageShortcutKey == nil)
    #expect(defaults.data(forKey: "nextLanguageShortcut") == Data())
    let key = ShortcutKey(modifiers: [.control], character: "l")!
    settings.nextLanguageShortcutKey = key
    #expect(VoiceInputSettings(defaults: defaults).nextLanguageShortcutKey == key)
    settings.nextLanguageShortcutKey = nil
    #expect(defaults.data(forKey: "nextLanguageShortcut") == Data())
    #expect(VoiceInputSettings(defaults: defaults).nextLanguageShortcutKey == nil)
  }

  @Test(arguments: [false, true])
  func malformedNextLanguageShortcutIsReportedAndReset(usingInvalidType: Bool) {
    let defaults = TemporaryDefaultsSuite().open()
    if usingInvalidType {
      defaults.set("invalid", forKey: "nextLanguageShortcut")
    } else {
      defaults.set(Data("invalid".utf8), forKey: "nextLanguageShortcut")
    }
    let settings = Settings(defaults: defaults)
    #expect(settings.voiceInput.nextLanguageShortcutKey == nil)
    #expect(settings.loadFailures.contains(.nextLanguageShortcut))
    #expect(defaults.data(forKey: "nextLanguageShortcut") == Data())
  }

  @Test func persistsVoiceInputEnabled() {
    let defaults = makeDefaults()

    let settings = VoiceInputSettings(defaults: defaults)
    settings.isVoiceInputEnabled = false

    let reloaded = VoiceInputSettings(defaults: defaults)
    #expect(!reloaded.isVoiceInputEnabled)
    #expect(defaults.string(forKey: "voiceInputMode") == "off")
  }

  @Test func defaultSpeechAnalyzerLocale() {
    let settings = VoiceInputSettings(defaults: makeDefaults())
    #expect(settings.speechAnalyzerLocale == VoiceInputSettings.systemSpeechAnalyzerLocale())
  }

  @Test func persistsSpeechAnalyzerLocale() {
    let defaults = makeDefaults()

    let settings = VoiceInputSettings(defaults: defaults)
    settings.speechAnalyzerLocale = "en-US"

    let reloaded = VoiceInputSettings(defaults: defaults)
    #expect(reloaded.speechAnalyzerLocale == "en-US")
  }

  @Test func persistsJapaneseRecognizer() {
    let defaults = makeDefaults()
    let settings = VoiceInputSettings(defaults: defaults)
    #expect(settings.japaneseRecognizer == .macOS)
    settings.japaneseRecognizer = .haas
    #expect(VoiceInputSettings(defaults: defaults).japaneseRecognizer == .haas)
  }

  @Test(arguments: [("ja-JP", SpeechRecognizerKind.haas), ("ja_JP", .haas), ("en-US", .macOS)])
  func haasRecognizesOnlyJapanese(locale: String, expected: SpeechRecognizerKind) {
    let settings = VoiceInputSettings(defaults: makeDefaults())
    settings.japaneseRecognizer = .haas
    settings.speechAnalyzerLocale = locale
    #expect(settings.recognizer == expected)
  }

  @Test func systemSpeechAnalyzerLocaleMapping() {
    #expect(VoiceInputSettings.systemSpeechAnalyzerLocale(preferredLanguage: "ja-JP") == "ja-JP")
    #expect(VoiceInputSettings.systemSpeechAnalyzerLocale(preferredLanguage: "en-US") == "en-US")
    #expect(
      VoiceInputSettings.systemSpeechAnalyzerLocale(preferredLanguage: "zh-Hant-TW") == "zh-Hant-TW"
    )
    #expect(VoiceInputSettings.systemSpeechAnalyzerLocale(preferredLanguage: "en_US") == "en-US")
    #expect(VoiceInputSettings.systemSpeechAnalyzerLocale(preferredLanguage: "") == "en-US")
    #expect(VoiceInputSettings.systemSpeechAnalyzerLocale(preferredLanguage: nil) == "en-US")
  }

  @Test func persistsAudioInputDeviceUID() {
    let defaults = makeDefaults()

    let settings = VoiceInputSettings(defaults: defaults)
    settings.audioInputDeviceUID = "BuiltInMicrophoneDevice"

    let reloaded = VoiceInputSettings(defaults: defaults)
    #expect(reloaded.audioInputDeviceUID == "BuiltInMicrophoneDevice")
  }

  @Test func persistsNilAudioInputDeviceUID() {
    let defaults = makeDefaults()

    let settings = VoiceInputSettings(defaults: defaults)
    #expect(settings.audioInputDeviceUID == nil)
    settings.audioInputDeviceUID = "SomeDevice"
    settings.audioInputDeviceUID = nil

    let reloaded = VoiceInputSettings(defaults: defaults)
    #expect(reloaded.audioInputDeviceUID == nil)
  }

  @Test func persistsAudioInputDeviceName() {
    let defaults = makeDefaults()
    let settings = VoiceInputSettings(defaults: defaults)
    settings.audioInputDeviceName = "AirPods Pro"
    let reloaded = VoiceInputSettings(defaults: defaults)
    #expect(reloaded.audioInputDeviceName == "AirPods Pro")
  }

  @Test func persistsNilAudioInputDeviceName() {
    let defaults = makeDefaults()
    let settings = VoiceInputSettings(defaults: defaults)
    #expect(settings.audioInputDeviceName == nil)
    settings.audioInputDeviceName = "AirPods Pro"
    settings.audioInputDeviceName = nil
    let reloaded = VoiceInputSettings(defaults: defaults)
    #expect(reloaded.audioInputDeviceName == nil)
  }

  @Test(arguments: ["dictation", "speechAnalyzer", "on"])
  func migratesEnabledValuesToOn(_ rawValue: String) {
    let defaults = makeDefaults()
    defaults.set(rawValue, forKey: "voiceInputMode")

    let settings = VoiceInputSettings(defaults: defaults)

    #expect(settings.isVoiceInputEnabled)
    #expect(defaults.string(forKey: "voiceInputMode") == "on")
  }

  @Test func migratesOffValueToOff() {
    let defaults = makeDefaults()
    defaults.set("off", forKey: "voiceInputMode")

    let settings = VoiceInputSettings(defaults: defaults)

    #expect(!settings.isVoiceInputEnabled)
    #expect(defaults.string(forKey: "voiceInputMode") == "off")
  }

  @Test(arguments: [nil, "unexpected"])
  func migratesMissingAndUnknownValuesToOn(_ rawValue: String?) {
    let defaults = makeDefaults()
    if let rawValue { defaults.set(rawValue, forKey: "voiceInputMode") }

    let settings = VoiceInputSettings(defaults: defaults)

    #expect(settings.isVoiceInputEnabled)
    #expect(defaults.string(forKey: "voiceInputMode") == "on")
  }

}
