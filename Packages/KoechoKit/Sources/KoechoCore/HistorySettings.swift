import Foundation
import Observation

@MainActor @Observable
public final class HistorySettings {
  public static let defaultMaxCount = 500
  public static let defaultRetentionDays = 30

  private let defaults: UserDefaults
  public let loadFailures: Set<SettingsKey>

  public var isHistoryEnabled: Bool {
    didSet { save([.isHistoryEnabled]) }
  }

  private var maxCountLimit: Int?
  public var historyMaxCount: Int? {
    get { maxCountLimit }
    set {
      guard let newValue else { return }
      maxCountLimit = max(1, newValue)
      save([.historyMaxCount])
    }
  }

  private var retentionDaysLimit: Int?
  public var historyRetentionDays: Int? {
    get { retentionDaysLimit }
    set {
      guard let newValue else { return }
      retentionDaysLimit = max(1, newValue)
      save([.historyRetentionDays])
    }
  }

  public init(defaults: UserDefaults) {
    self.defaults = defaults

    var reader = SettingsValueReader(defaults: defaults)
    isHistoryEnabled = reader.boolean(.isHistoryEnabled) ?? true
    maxCountLimit = reader.integer(.historyMaxCount, whenMissing: Self.defaultMaxCount).map { max(1, $0) }
    retentionDaysLimit = reader.integer(.historyRetentionDays, whenMissing: Self.defaultRetentionDays).map { max(1, $0) }
    loadFailures = reader.failures

    save([.isHistoryEnabled, .historyMaxCount, .historyRetentionDays])
  }

  private func save(_ keys: Set<SettingsKey>) {
    if keys.contains(.isHistoryEnabled) {
      defaults.set(isHistoryEnabled, forKey: SettingsKey.isHistoryEnabled.rawValue)
    }
    if keys.contains(.historyMaxCount), let maxCountLimit {
      defaults.set(maxCountLimit, forKey: SettingsKey.historyMaxCount.rawValue)
    }
    if keys.contains(.historyRetentionDays), let retentionDaysLimit {
      defaults.set(retentionDaysLimit, forKey: SettingsKey.historyRetentionDays.rawValue)
    }
  }
}
