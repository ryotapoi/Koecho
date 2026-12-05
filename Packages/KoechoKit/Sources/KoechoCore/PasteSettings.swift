import CoreFoundation
import Foundation
import Observation

@MainActor @Observable
public final class PasteSettings {
  private static let pinAtInputStartKey = "pinsApplicationAtInputStart"

  private let defaults: UserDefaults

  public var pinsApplicationAtInputStart: Bool {
    didSet { defaults.set(pinsApplicationAtInputStart, forKey: Self.pinAtInputStartKey) }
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

    if let value = defaults.object(forKey: Self.pinAtInputStartKey),
      CFGetTypeID(value as CFTypeRef) == CFBooleanGetTypeID()
    {
      pinsApplicationAtInputStart = value as? Bool ?? false
    } else {
      pinsApplicationAtInputStart = false
    }
    _pasteDelay = max(0, defaults.object(forKey: "pasteDelay") as? TimeInterval ?? 2.0)

    save()
  }

  private func save() {
    defaults.set(_pasteDelay, forKey: "pasteDelay")
  }
}
