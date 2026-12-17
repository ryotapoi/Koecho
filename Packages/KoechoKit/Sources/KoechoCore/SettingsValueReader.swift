import CoreFoundation
import Foundation

struct SettingsValueReader {
  let defaults: UserDefaults
  private(set) var failures: Set<SettingsKey> = []

  mutating func read<Value>(
    _ setting: SettingsKey,
    whenMissing: Value? = nil,
    decode: (Any) -> Value?
  ) -> Value? {
    guard let stored = defaults.object(forKey: setting.rawValue) else { return whenMissing }
    guard let value = decode(stored) else {
      failures.insert(setting)
      return nil
    }
    return value
  }

  mutating func boolean(_ setting: SettingsKey) -> Bool? {
    read(setting) { value in
      guard CFGetTypeID(value as CFTypeRef) == CFBooleanGetTypeID() else { return nil }
      return value as? Bool
    }
  }

  mutating func integer(_ setting: SettingsKey, whenMissing: Int) -> Int? {
    read(setting, whenMissing: whenMissing) { value in
      Self.number(from: value) as? Int
    }
  }

  mutating func finiteDouble(_ setting: SettingsKey) -> Double? {
    read(setting) { value in
      guard let number = Self.number(from: value)?.doubleValue, number.isFinite else { return nil }
      return number
    }
  }

  private static func number(from value: Any) -> NSNumber? {
    guard let number = value as? NSNumber,
      CFGetTypeID(number) == CFNumberGetTypeID()
    else { return nil }
    return number
  }
}
