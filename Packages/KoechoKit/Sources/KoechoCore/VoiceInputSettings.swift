import Foundation
import Observation
import os

public enum SpeechRecognizerKind: String, CaseIterable, Sendable {
  case macOS
  case haas
  case haasInt8
}

@MainActor @Observable
public final class VoiceInputSettings {
  private let defaults: UserDefaults
  private let logger = Logger(subsystem: Logger.koechoSubsystem, category: "VoiceInputSettings")
  public private(set) var loadFailures: Set<SettingsKey> = []

  private var _voiceInputShortcutKey: ShortcutKey?
  public var voiceInputShortcutKey: ShortcutKey? {
    get { _voiceInputShortcutKey }
    set {
      _voiceInputShortcutKey = newValue
      save()
    }
  }

  private var _nextLanguageShortcutKey: ShortcutKey?
  public var nextLanguageShortcutKey: ShortcutKey? {
    get { _nextLanguageShortcutKey }
    set {
      _nextLanguageShortcutKey = newValue
      save()
    }
  }

  private var _isVoiceInputEnabled: Bool
  public var isVoiceInputEnabled: Bool {
    get { _isVoiceInputEnabled }
    set {
      _isVoiceInputEnabled = newValue
      save()
    }
  }

  private var _speechAnalyzerLocale: String
  public var speechAnalyzerLocale: String {
    get { _speechAnalyzerLocale }
    set {
      _speechAnalyzerLocale = newValue
      save()
    }
  }

  private var _japaneseRecognizer: SpeechRecognizerKind
  public var japaneseRecognizer: SpeechRecognizerKind {
    get { _japaneseRecognizer }
    set {
      _japaneseRecognizer = newValue
      save()
    }
  }

  public var recognizesJapanese: Bool {
    Locale(identifier: speechAnalyzerLocale).language.languageCode == .japanese
  }

  public var recognizer: SpeechRecognizerKind {
    recognizesJapanese ? japaneseRecognizer : .macOS
  }

  private var _audioInputDeviceUID: String?
  public var audioInputDeviceUID: String? {
    get { _audioInputDeviceUID }
    set {
      _audioInputDeviceUID = newValue
      save()
    }
  }

  private var _audioInputDeviceName: String?
  public var audioInputDeviceName: String? {
    get { _audioInputDeviceName }
    set {
      _audioInputDeviceName = newValue
      save()
    }
  }

  public init(defaults: UserDefaults) {
    self.defaults = defaults
    _voiceInputShortcutKey = nil
    _nextLanguageShortcutKey = nil

    var reader = SettingsValueReader(defaults: defaults)
    _isVoiceInputEnabled = reader.read(.voiceInputMode) { stored in
      switch stored as? String {
      case "off": false
      case "dictation", "speechAnalyzer", "on": true
      default: nil
      }
    } ?? true
    _speechAnalyzerLocale = reader.read(.speechAnalyzerLocale) { $0 as? String }
      ?? Self.systemSpeechAnalyzerLocale()
    _japaneseRecognizer = reader.read(.japaneseRecognizer) { stored in
      (stored as? String).flatMap(SpeechRecognizerKind.init(rawValue:))
    } ?? .macOS
    _audioInputDeviceUID = reader.read(.audioInputDeviceUID) { $0 as? String }
    _audioInputDeviceName = reader.read(.audioInputDeviceName) { $0 as? String }
    loadFailures = reader.failures

    if let storedShortcut = defaults.object(forKey: SettingsKey.voiceInputShortcut.rawValue) {
      if let data = storedShortcut as? Data {
        do {
          _voiceInputShortcutKey = try ShortcutKey.decodeOptional(from: data)
        } catch {
          logger.warning("Failed to decode voiceInputShortcut, using nil")
          loadFailures.insert(.voiceInputShortcut)
        }
      } else {
        loadFailures.insert(.voiceInputShortcut)
      }
    } else {
      _voiceInputShortcutKey = ShortcutKey(modifiers: [.control], character: "v")!
    }

    if let storedShortcut = defaults.object(forKey: SettingsKey.nextLanguageShortcut.rawValue) {
      if let data = storedShortcut as? Data {
        do {
          _nextLanguageShortcutKey = try ShortcutKey.decodeOptional(from: data)
        } catch {
          logger.warning("Failed to decode nextLanguageShortcut, using nil")
          loadFailures.insert(.nextLanguageShortcut)
        }
      } else {
        loadFailures.insert(.nextLanguageShortcut)
      }
    }

    save()
  }

  nonisolated public static func systemSpeechAnalyzerLocale(
    preferredLanguage: String? = Locale.preferredLanguages.first
  ) -> String {
    guard let preferred = preferredLanguage, !preferred.isEmpty else {
      return "en-US"
    }
    return preferred.replacing("_", with: "-")
  }

  private func save() {
    do {
      defaults.set(try ShortcutKey.encodeOptional(_voiceInputShortcutKey), forKey: SettingsKey.voiceInputShortcut.rawValue)
    } catch {
      logger.error("Failed to encode voiceInputShortcut: \(error.localizedDescription)")
    }
    do {
      defaults.set(try ShortcutKey.encodeOptional(_nextLanguageShortcutKey), forKey: SettingsKey.nextLanguageShortcut.rawValue)
    } catch {
      logger.error("Failed to encode nextLanguageShortcut: \(error.localizedDescription)")
    }
    defaults.set(_isVoiceInputEnabled ? "on" : "off", forKey: SettingsKey.voiceInputMode.rawValue)
    defaults.set(_speechAnalyzerLocale, forKey: SettingsKey.speechAnalyzerLocale.rawValue)
    defaults.set(_japaneseRecognizer.rawValue, forKey: SettingsKey.japaneseRecognizer.rawValue)
    if let uid = _audioInputDeviceUID {
      defaults.set(uid, forKey: SettingsKey.audioInputDeviceUID.rawValue)
    } else {
      defaults.removeObject(forKey: SettingsKey.audioInputDeviceUID.rawValue)
    }
    if let name = _audioInputDeviceName {
      defaults.set(name, forKey: SettingsKey.audioInputDeviceName.rawValue)
    } else {
      defaults.removeObject(forKey: SettingsKey.audioInputDeviceName.rawValue)
    }
  }
}
