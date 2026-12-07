import Foundation
import Observation

@MainActor @Observable
public final class HistorySettings {
  public static let defaultMaxCount = 500
  public static let defaultRetentionDays = 30

  private let defaults: UserDefaults
  public let loadFailures: Set<SettingsLoadFailure>

  public var isHistoryEnabled: Bool {
    didSet { defaults.set(isHistoryEnabled, forKey: SettingsLoadFailure.isHistoryEnabled.rawValue) }
  }

  private var maxCountLimit: Int?
  public var historyMaxCount: Int? {
    get { maxCountLimit }
    set {
      guard let newValue else { return }
      maxCountLimit = max(1, newValue)
      defaults.set(maxCountLimit, forKey: SettingsLoadFailure.historyMaxCount.rawValue)
    }
  }

  private var retentionDaysLimit: Int?
  public var historyRetentionDays: Int? {
    get { retentionDaysLimit }
    set {
      guard let newValue else { return }
      retentionDaysLimit = max(1, newValue)
      defaults.set(retentionDaysLimit, forKey: SettingsLoadFailure.historyRetentionDays.rawValue)
    }
  }

  public init(defaults: UserDefaults) {
    self.defaults = defaults

    var reader = SettingsValueReader(defaults: defaults)
    isHistoryEnabled = reader.boolean(.isHistoryEnabled) ?? true
    maxCountLimit = reader.integer(.historyMaxCount, whenMissing: Self.defaultMaxCount).map { max(1, $0) }
    retentionDaysLimit = reader.integer(.historyRetentionDays, whenMissing: Self.defaultRetentionDays).map { max(1, $0) }
    loadFailures = reader.failures

    defaults.set(isHistoryEnabled, forKey: SettingsLoadFailure.isHistoryEnabled.rawValue)
    if let maxCountLimit {
      defaults.set(maxCountLimit, forKey: SettingsLoadFailure.historyMaxCount.rawValue)
    }
    if let retentionDaysLimit {
      defaults.set(retentionDaysLimit, forKey: SettingsLoadFailure.historyRetentionDays.rawValue)
    }
  }
}
