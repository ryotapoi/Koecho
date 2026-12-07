import Foundation
import Observation

@MainActor @Observable
public final class PasteSettings {
  private let defaults: UserDefaults
  public let loadFailures: Set<SettingsLoadFailure>

  public var pinsApplicationAtInputStart: Bool {
    didSet { defaults.set(pinsApplicationAtInputStart, forKey: SettingsLoadFailure.pinsApplicationAtInputStart.rawValue) }
  }

  private var _pasteDelay: TimeInterval
  public var pasteDelay: TimeInterval {
    get { _pasteDelay }
    set {
      _pasteDelay = max(0, newValue)
      save()
    }
  }

  public init(defaults: UserDefaults) {
    self.defaults = defaults

    var reader = SettingsValueReader(defaults: defaults)
    pinsApplicationAtInputStart = reader.boolean(.pinsApplicationAtInputStart) ?? false
    _pasteDelay = max(0, reader.finiteDouble(.pasteDelay) ?? 2.0)
    loadFailures = reader.failures

    if loadFailures.contains(.pinsApplicationAtInputStart) {
      defaults.set(pinsApplicationAtInputStart, forKey: SettingsLoadFailure.pinsApplicationAtInputStart.rawValue)
    }
    save()
  }

  private func save() {
    defaults.set(_pasteDelay, forKey: SettingsLoadFailure.pasteDelay.rawValue)
  }
}
