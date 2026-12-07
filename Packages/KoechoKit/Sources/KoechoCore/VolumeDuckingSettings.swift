import Foundation
import Observation

@MainActor @Observable
public final class VolumeDuckingSettings {
  private let defaults: UserDefaults
  public let loadFailures: Set<SettingsLoadFailure>

  private var _isVolumeDuckingEnabled: Bool
  public var isVolumeDuckingEnabled: Bool {
    get { _isVolumeDuckingEnabled }
    set {
      _isVolumeDuckingEnabled = newValue
      save()
    }
  }

  private var _volumeDuckingLevel: Float
  public var volumeDuckingLevel: Float {
    get { _volumeDuckingLevel }
    set {
      _volumeDuckingLevel = max(0, min(1, newValue))
      save()
    }
  }

  public init(defaults: UserDefaults) {
    self.defaults = defaults

    var reader = SettingsValueReader(defaults: defaults)
    _isVolumeDuckingEnabled = reader.boolean(.isVolumeDuckingEnabled) ?? false
    _volumeDuckingLevel = Float(max(0, min(1, reader.finiteDouble(.volumeDuckingLevel) ?? 0.05)))
    loadFailures = reader.failures

    save()
  }

  private func save() {
    defaults.set(_isVolumeDuckingEnabled, forKey: SettingsLoadFailure.isVolumeDuckingEnabled.rawValue)
    defaults.set(_volumeDuckingLevel, forKey: SettingsLoadFailure.volumeDuckingLevel.rawValue)
  }
}
