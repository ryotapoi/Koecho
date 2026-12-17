import Foundation
import Observation

@MainActor @Observable
public final class PasteSettings {
  private let defaults: UserDefaults
  public let loadFailures: Set<SettingsKey>

  public var pinsApplicationAtInputStart: Bool {
    didSet { save([.pinsApplicationAtInputStart]) }
  }

  private var _pasteDelay: TimeInterval
  public var pasteDelay: TimeInterval {
    get { _pasteDelay }
    set {
      _pasteDelay = max(0, newValue)
      save([.pasteDelay])
    }
  }

  public init(defaults: UserDefaults) {
    self.defaults = defaults

    var reader = SettingsValueReader(defaults: defaults)
    pinsApplicationAtInputStart = reader.boolean(.pinsApplicationAtInputStart) ?? false
    _pasteDelay = max(0, reader.finiteDouble(.pasteDelay) ?? 2.0)
    loadFailures = reader.failures

    if loadFailures.contains(.pinsApplicationAtInputStart) {
      save([.pinsApplicationAtInputStart, .pasteDelay])
    } else {
      save([.pasteDelay])
    }
  }

  private func save(_ keys: Set<SettingsKey>) {
    if keys.contains(.pinsApplicationAtInputStart) {
      defaults.set(pinsApplicationAtInputStart, forKey: SettingsKey.pinsApplicationAtInputStart.rawValue)
    }
    if keys.contains(.pasteDelay) {
      defaults.set(_pasteDelay, forKey: SettingsKey.pasteDelay.rawValue)
    }
  }
}
