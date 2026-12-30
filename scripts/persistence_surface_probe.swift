import CoreFoundation
import Foundation
import KoechoCore

@main
enum PersistenceSurfaceProbe {
  enum ProbeError: Error {
    case unavailableDefaults
    case unexpectedSettingsKeys(expected: [String], observed: [String])
    case unexpectedHistoryFiles([String])
    case unsupportedValue(String)
  }

  @MainActor static func main() throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("koecho-persistence-surface-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let suite = root.appendingPathComponent("defaults").path
    guard let defaults = UserDefaults(suiteName: suite) else { throw ProbeError.unavailableDefaults }
    let directory = root.appendingPathComponent("history", isDirectory: true)

    let settings = Settings(defaults: defaults)
    populate(settings)
    let history = HistoryStore(directoryURL: directory)
    history.add(text: "Example", settings: settings.history)

    let keys = SettingsKey.allCases.map(\.rawValue)
    let populated = defaults.persistentDomain(forName: suite) ?? [:]
    guard Set(populated.keys) == Set(keys) else {
      throw ProbeError.unexpectedSettingsKeys(expected: keys.sorted(), observed: populated.keys.sorted())
    }
    clearOptionalValues(in: settings)
    settings.voiceInput.isVoiceInputEnabled = false
    let afterClearing = defaults.persistentDomain(forName: suite) ?? [:]

    for key in keys {
      let populatedShape = try shape(populated[key])
      let afterClearingShape = try shape(afterClearing[key])
      if afterClearingShape != populatedShape {
        print("UserDefaults \(key) = \(populatedShape); nil = \(afterClearingShape)")
      } else if key == SettingsKey.voiceInputMode.rawValue {
        print("UserDefaults \(key) = \(populatedShape); enabled = \(populated[key]!); disabled = \(afterClearing[key]!)")
      } else {
        print("UserDefaults \(key) = \(populatedShape)")
      }
    }

    let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
    guard files.count == 1, let file = files.first else {
      throw ProbeError.unexpectedHistoryFiles(files.map(\.lastPathComponent).sorted())
    }
    let json = try JSONSerialization.jsonObject(with: Data(contentsOf: file))
    print("History \(file.lastPathComponent) = \(try shape(json))")
  }

  @MainActor private static func populate(_ settings: Settings) {
    let shortcut = ShortcutKey(modifiers: [.control], character: "g")!
    let script = Script(name: "Custom", scriptPath: "/bin/cat", shortcutKey: shortcut)
    settings.script.addScript(script)
    settings.script.addScript(Script(
      id: UUID(), builtin: BuiltinScript(feature: .increaseIndent, indentationWidth: .four)!,
      display: Script.Display(name: "Indent", symbolName: "text.alignleft")
    ))
    settings.script.autoRunScriptId = script.id
    settings.script.autoRunShortcutKey = shortcut
    settings.script.scriptTimeout = 31.5
    settings.replacement.addReplacementRule(ReplacementRule(pattern: "a", replacement: "b"))
    settings.replacement.replacementShortcutKey = shortcut
    settings.replacement.replacementAllShortcutKey = shortcut
    settings.replacement.nextReplacementCandidateShortcutKey = shortcut
    settings.replacement.previousReplacementCandidateShortcutKey = shortcut
    settings.voiceInput.isVoiceInputEnabled = true
    settings.voiceInput.voiceInputShortcutKey = shortcut
    settings.voiceInput.nextLanguageShortcutKey = shortcut
    settings.voiceInput.japaneseRecognizer = .haas
    settings.voiceInput.audioInputDeviceUID = "device-id"
    settings.voiceInput.audioInputDeviceName = "Example Mic"
    settings.paste.pinsApplicationAtInputStart = true
    settings.paste.pasteDelay = 2.5
    settings.volumeDucking.volumeDuckingLevel = 0.25
  }

  @MainActor private static func clearOptionalValues(in settings: Settings) {
    settings.script.autoRunScriptId = nil
    settings.script.autoRunShortcutKey = nil
    settings.replacement.replacementShortcutKey = nil
    settings.replacement.replacementAllShortcutKey = nil
    settings.replacement.nextReplacementCandidateShortcutKey = nil
    settings.replacement.previousReplacementCandidateShortcutKey = nil
    settings.voiceInput.voiceInputShortcutKey = nil
    settings.voiceInput.nextLanguageShortcutKey = nil
    settings.voiceInput.audioInputDeviceUID = nil
    settings.voiceInput.audioInputDeviceName = nil
  }

  private static func shape(_ value: Any?) throws -> String {
    switch value {
    case nil:
      return "absent key"
    case is NSNull:
      return "null"
    case let data as Data:
      guard !data.isEmpty else { return "empty Data" }
      let json = try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
      return "JSON Data \(try shape(json))"
    case let string as String:
      if UUID(uuidString: string) != nil { return "UUID string" }
      if ISO8601DateFormatter().date(from: string) != nil { return "ISO 8601 string" }
      return "string"
    case let number as NSNumber:
      if CFGetTypeID(number) == CFBooleanGetTypeID() { return "boolean" }
      return ["f", "d"].contains(String(cString: number.objCType)) ? "real" : "integer"
    case let array as [Any]:
      let elements = Set(try array.map { try shape($0) }).sorted()
      return "[\(elements.joined(separator: " | "))]"
    case let object as [String: Any]:
      let fields = try object.keys.sorted().map { key in "\(key): \(try shape(object[key]))" }
      return "{\(fields.joined(separator: ", "))}"
    default:
      throw ProbeError.unsupportedValue(String(describing: value))
    }
  }
}
