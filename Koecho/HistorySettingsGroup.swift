import KoechoCore
import KoechoPlatform
import SwiftUI

struct HistorySettingsGroup: View {
  @Bindable var settings: HistorySettings
  let historyStore: HistoryStore
  @Binding var isShowingClearError: Bool

  var body: some View {
    Form {
      Section("History") {
        Toggle("Enable History", isOn: $settings.isHistoryEnabled)
        HistoryLimitField(
          "Max entries", value: $settings.historyMaxCount,
          defaultValue: HistorySettings.defaultMaxCount, onChange: purgeHistory
        )
        HistoryLimitField(
          "Retention days", value: $settings.historyRetentionDays,
          defaultValue: HistorySettings.defaultRetentionDays, onChange: purgeHistory
        )
      }
    }
    .formStyle(.grouped)
    .contentMargins(.bottom, 0, for: .scrollContent)
    .scrollDisabled(true)
    .fixedSize(horizontal: false, vertical: true)
  }

  private func purgeHistory() {
    if historyStore.purge(settings: settings) == .failed {
      isShowingClearError = true
    }
  }
}
