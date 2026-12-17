import Foundation
import Observation
import os

@MainActor @Observable
public final class ReplacementSettings {
  static let defaultReplacementShortcutKey = ShortcutKey(modifiers: [.command], character: "r")!

  static let defaultReplacementAllShortcutKey = ShortcutKey(modifiers: [.command, .shift], character: "r")!

  static let defaultNextReplacementCandidateShortcutKey = ShortcutKey(modifiers: [.command], character: "g")!

  static let defaultPreviousReplacementCandidateShortcutKey = ShortcutKey(
    modifiers: [.command, .shift], character: "g")!

  private let defaults: UserDefaults
  private let logger = Logger(subsystem: Logger.koechoSubsystem, category: "ReplacementSettings")

  public private(set) var loadFailures: Set<SettingsKey> = []
  public private(set) var isReplacementRulesProtected = false

  private var _replacementRules: [ReplacementRule]
  public var replacementRules: [ReplacementRule] {
    get { _replacementRules }
    set {
      guard !isReplacementRulesProtected else { return }
      _replacementRules = newValue
      save()
    }
  }

  private var _replacementShortcutKey: ShortcutKey?
  public var replacementShortcutKey: ShortcutKey? {
    get { _replacementShortcutKey }
    set {
      _replacementShortcutKey = newValue
      save()
    }
  }

  private var _replacementAllShortcutKey: ShortcutKey?
  public var replacementAllShortcutKey: ShortcutKey? {
    get { _replacementAllShortcutKey }
    set {
      _replacementAllShortcutKey = newValue
      save()
    }
  }

  private var _nextReplacementCandidateShortcutKey: ShortcutKey?
  public var nextReplacementCandidateShortcutKey: ShortcutKey? {
    get { _nextReplacementCandidateShortcutKey }
    set {
      _nextReplacementCandidateShortcutKey = newValue
      save()
    }
  }

  private var _previousReplacementCandidateShortcutKey: ShortcutKey?
  public var previousReplacementCandidateShortcutKey: ShortcutKey? {
    get { _previousReplacementCandidateShortcutKey }
    set {
      _previousReplacementCandidateShortcutKey = newValue
      save()
    }
  }

  private var _isAutoReplacementEnabled: Bool
  public var isAutoReplacementEnabled: Bool {
    get { _isAutoReplacementEnabled }
    set {
      _isAutoReplacementEnabled = newValue
      save()
    }
  }

  public init(defaults: UserDefaults) {
    self.defaults = defaults
    _replacementRules = []
    _replacementShortcutKey = Self.defaultReplacementShortcutKey
    _replacementAllShortcutKey = Self.defaultReplacementAllShortcutKey
    var reader = SettingsValueReader(defaults: defaults)
    _isAutoReplacementEnabled = reader.boolean(.isAutoReplacementEnabled) ?? false
    loadFailures = reader.failures

    _nextReplacementCandidateShortcutKey = loadCandidateShortcut(
      .nextReplacementCandidateShortcut, default: Self.defaultNextReplacementCandidateShortcutKey)
    _previousReplacementCandidateShortcutKey = loadCandidateShortcut(
      .previousReplacementCandidateShortcut, default: Self.defaultPreviousReplacementCandidateShortcutKey)

    if let storedRules = defaults.object(forKey: SettingsKey.replacementRules.rawValue) {
      if let data = storedRules as? Data {
        do {
          let rules = try JSONDecoder().decode([ReplacementRule].self, from: data)
          guard Set(rules.map(\.id)).count == rules.count else {
            throw DecodingError.dataCorrupted(
              .init(
                codingPath: [], debugDescription: "Duplicate replacement rule IDs"))
          }
          _replacementRules = rules
        } catch {
          logger.warning("Failed to decode replacement rules: \(error.localizedDescription)")
          loadFailures.insert(.replacementRules)
          isReplacementRulesProtected = true
        }
      } else {
        loadFailures.insert(.replacementRules)
        isReplacementRulesProtected = true
      }
    }

    if let storedShortcut = defaults.object(forKey: SettingsKey.replacementShortcut.rawValue) {
      if let data = storedShortcut as? Data {
        do {
          _replacementShortcutKey = try ShortcutKey.decodeOptional(from: data)
        } catch {
          logger.warning("Failed to decode replacementShortcut, using default")
          loadFailures.insert(.replacementShortcut)
          _replacementShortcutKey = Self.defaultReplacementShortcutKey
        }
      } else {
        loadFailures.insert(.replacementShortcut)
        _replacementShortcutKey = Self.defaultReplacementShortcutKey
      }
    } else {
      _replacementShortcutKey = Self.defaultReplacementShortcutKey
    }

    if let storedShortcut = defaults.object(forKey: SettingsKey.replacementAllShortcut.rawValue) {
      if let data = storedShortcut as? Data {
        do {
          _replacementAllShortcutKey = try ShortcutKey.decodeOptional(from: data)
        } catch {
          logger.warning("Failed to decode replacementAllShortcut, using default")
          loadFailures.insert(.replacementAllShortcut)
          _replacementAllShortcutKey = Self.defaultReplacementAllShortcutKey
        }
      } else {
        loadFailures.insert(.replacementAllShortcut)
        _replacementAllShortcutKey = Self.defaultReplacementAllShortcutKey
      }
    } else {
      _replacementAllShortcutKey = Self.defaultReplacementAllShortcutKey
    }

    save()
  }

  @discardableResult
  public func addReplacementRule(_ rule: ReplacementRule) -> Bool {
    guard !isReplacementRulesProtected else { return false }
    _replacementRules.append(rule)
    save()
    return true
  }

  public func updateReplacementRule(_ rule: ReplacementRule) {
    guard !isReplacementRulesProtected else { return }
    guard let index = replacementRules.firstIndex(where: { $0.id == rule.id }) else { return }
    replacementRules[index] = rule
  }

  public func deleteReplacementRule(id: UUID) {
    guard !isReplacementRulesProtected else { return }
    replacementRules.removeAll { $0.id == id }
  }

  public func moveReplacementRules(from source: IndexSet, to destination: Int) {
    guard !isReplacementRulesProtected else { return }
    _replacementRules.moveElements(fromOffsets: source, toOffset: destination)
    save()
  }

  public func resetReplacementRules() {
    _replacementRules = []
    isReplacementRulesProtected = false
    save()
  }

  private func loadCandidateShortcut(_ setting: SettingsKey, default fallback: ShortcutKey) -> ShortcutKey? {
    guard let stored = defaults.object(forKey: setting.rawValue) else { return fallback }
    if let data = stored as? Data {
      do {
        return try ShortcutKey.decodeOptional(from: data)
      } catch {
        logger.warning("Failed to decode \(setting.rawValue), using default")
      }
    }
    loadFailures.insert(setting)
    return fallback
  }

  private func save() {
    if !isReplacementRulesProtected {
      do {
        let data = try JSONEncoder().encode(_replacementRules)
        defaults.set(data, forKey: SettingsKey.replacementRules.rawValue)
      } catch {
        logger.error("Failed to encode replacement rules: \(error.localizedDescription)")
      }
    }
    let shortcuts: [(SettingsKey, ShortcutKey?)] = [
      (.replacementShortcut, _replacementShortcutKey),
      (.replacementAllShortcut, _replacementAllShortcutKey),
      (.nextReplacementCandidateShortcut, nextReplacementCandidateShortcutKey),
      (.previousReplacementCandidateShortcut, previousReplacementCandidateShortcutKey),
    ]
    for (key, shortcut) in shortcuts {
      do {
        defaults.set(try ShortcutKey.encodeOptional(shortcut), forKey: key.rawValue)
      } catch {
        logger.error("Failed to encode \(key.rawValue): \(error.localizedDescription)")
      }
    }
    defaults.set(_isAutoReplacementEnabled, forKey: SettingsKey.isAutoReplacementEnabled.rawValue)
  }
}
