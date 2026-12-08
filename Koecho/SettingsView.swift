import KoechoCore
import KoechoPlatform
import SwiftUI

struct SettingsView: View {
  let appState: AppState
  private var settings: KoechoCore.Settings { appState.settings }
  let historyStore: HistoryStore
  let onChangeRecognition: @MainActor (InputPanelState.RecognitionChange) async -> Void
  let onSpeechLocalesChanged: @MainActor () async -> Void
  @State private var selection: SettingsPage = .general

  init(
    appState: AppState,
    historyStore: HistoryStore,
    onChangeRecognition: @escaping @MainActor (InputPanelState.RecognitionChange) async -> Void,
    onSpeechLocalesChanged: @escaping @MainActor () async -> Void = {}
  ) {
    self.appState = appState
    self.historyStore = historyStore
    self.onChangeRecognition = onChangeRecognition
    self.onSpeechLocalesChanged = onSpeechLocalesChanged
  }

  var body: some View {
    NavigationSplitView(columnVisibility: .constant(.all)) {
      List(SettingsPage.allCases, selection: $selection) { page in
        Label(page.title, systemImage: page.icon)
          .tag(page)
      }
      .navigationSplitViewColumnWidth(200)
      .toolbar(removing: .sidebarToggle)
    } detail: {
      switch selection {
      case .general:
        GeneralSettingsView(
          appState: appState,
          paste: settings.paste,
          volumeDucking: settings.volumeDucking,
          onChangeRecognition: onChangeRecognition,
          onSpeechLocalesChanged: onSpeechLocalesChanged
        )
      case .shortcuts:
        HotkeySettingsView(
          settings: settings.hotkey,
          voiceInput: settings.voiceInput,
          replacement: settings.replacement,
          script: settings.script,
          shortcutConflicts: settings.inputPanelShortcutConflicts
        )
      case .replacementRules:
        ReplacementRuleManagementView(settings: settings.replacement)
      case .scripts:
        ScriptManagementView(
          settings: settings.script,
          shortcutConflicts: settings.inputPanelShortcutConflicts
        )
      case .history:
        HistoryView(historyStore: historyStore, historySettings: settings.history)
      }
    }
    .frame(minWidth: 600, minHeight: 400)
  }
}

enum SettingsPage: String, CaseIterable, Identifiable {
  case general
  case shortcuts
  case replacementRules
  case scripts
  case history

  var id: String { rawValue }

  var title: String {
    switch self {
    case .general: String(localized: "General")
    case .shortcuts: String(localized: "Shortcuts")
    case .replacementRules: String(localized: "Replacement.sidebar", defaultValue: "Replacement")
    case .scripts: String(localized: "Scripts")
    case .history: String(localized: "History")
    }
  }

  var icon: String {
    switch self {
    case .general: "gear"
    case .shortcuts: "keyboard"
    case .replacementRules: "arrow.2.squarepath"
    case .scripts: "applescript"
    case .history: "clock.arrow.circlepath"
    }
  }
}

// MARK: - Previews

#Preview("Default") {
  let defaults = UserDefaults(suiteName: "preview-settings-default")!
  let settings = KoechoCore.Settings(defaults: defaults)
  settings.voiceInput.isVoiceInputEnabled = true
  let dir = FileManager.default.temporaryDirectory
    .appendingPathComponent("preview-settings")
  try? FileManager.default.removeItem(at: dir)
  let store = HistoryStore(directoryURL: dir)
  let appState = AppState(settings: settings)
  return SettingsView(
    appState: appState,
    historyStore: store,
    onChangeRecognition: { appState.changeRecognition($0) }
  )
  .frame(width: 700, height: 500)
}
