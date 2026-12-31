import Foundation
import Observation

public enum HeadphoneDucking: String, CaseIterable, Sendable {
  case keep
  case mute
  case lower
}

@MainActor @Observable
public final class VolumeDuckingSettings {
  private let defaults: UserDefaults
  public let loadFailures: Set<SettingsKey>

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

  private var _headphoneDucking: HeadphoneDucking
  public var headphoneDucking: HeadphoneDucking {
    get { _headphoneDucking }
    set {
      _headphoneDucking = newValue
      save()
    }
  }

  private var _keepsVolumeWhileMicrophoneInUse: Bool
  public var keepsVolumeWhileMicrophoneInUse: Bool {
    get { _keepsVolumeWhileMicrophoneInUse }
    set {
      _keepsVolumeWhileMicrophoneInUse = newValue
      save()
    }
  }

  public init(defaults: UserDefaults) {
    self.defaults = defaults

    var reader = SettingsValueReader(defaults: defaults)
    _isVolumeDuckingEnabled = reader.boolean(.isVolumeDuckingEnabled) ?? false
    _volumeDuckingLevel = Float(max(0, min(1, reader.finiteDouble(.volumeDuckingLevel) ?? 0.05)))
    _headphoneDucking =
      reader.read(.headphoneDucking) { ($0 as? String).flatMap(HeadphoneDucking.init) } ?? .keep
    _keepsVolumeWhileMicrophoneInUse = reader.boolean(.keepsVolumeWhileMicrophoneInUse) ?? true
    loadFailures = reader.failures

    save()
  }

  private func save() {
    defaults.set(_isVolumeDuckingEnabled, forKey: SettingsKey.isVolumeDuckingEnabled.rawValue)
    defaults.set(_volumeDuckingLevel, forKey: SettingsKey.volumeDuckingLevel.rawValue)
    defaults.set(_headphoneDucking.rawValue, forKey: SettingsKey.headphoneDucking.rawValue)
    defaults.set(_keepsVolumeWhileMicrophoneInUse, forKey: SettingsKey.keepsVolumeWhileMicrophoneInUse.rawValue)
  }
}
