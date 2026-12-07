import Foundation
import Observation
import os

@MainActor @Observable
public final class HotkeySettings {
  private let defaults: UserDefaults
  public let loadFailures: Set<SettingsLoadFailure>
  private let logger = Logger(subsystem: Logger.koechoSubsystem, category: "HotkeySettings")

  private var _hotkeyConfig: HotkeyConfig
  public var hotkeyConfig: HotkeyConfig {
    get { _hotkeyConfig }
    set {
      var corrected = newValue
      if corrected.modifierKey == .fn {
        corrected.side = .left
      }
      _hotkeyConfig = corrected
      save()
    }
  }

  public init(defaults: UserDefaults) {
    self.defaults = defaults

    var reader = SettingsValueReader(defaults: defaults)
    _hotkeyConfig = reader.read(.hotkeyConfig) { stored in
      guard let data = stored as? Data else { return nil }
      return try? JSONDecoder().decode(HotkeyConfig.self, from: data)
    } ?? .default
    loadFailures = reader.failures
    if !loadFailures.isEmpty {
      logger.warning("Failed to decode hotkey config, using defaults")
    }

    save()
  }

  private func save() {
    do {
      let data = try JSONEncoder().encode(_hotkeyConfig)
      defaults.set(data, forKey: SettingsLoadFailure.hotkeyConfig.rawValue)
    } catch {
      logger.error("Failed to encode hotkey config: \(error.localizedDescription)")
    }
  }
}
