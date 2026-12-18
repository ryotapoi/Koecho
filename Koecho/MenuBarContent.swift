import AppKit
import KoechoCore
import KoechoPlatform
import SwiftUI

struct MenuBarContent: View {
  let appState: AppState
  let historyStore: HistoryStore
  let downloadedLocales: [LocaleItem]
  let onOpenPanel: () -> Void
  let onCancelInput: () -> Void
  let onSwitchLanguage: (String) -> Void
  let onQuit: () -> Void
  @Environment(\.openWindow) private var openWindow

  var body: some View {
    let panelActions: InputPanelState.AvailableActions = appState.panelActions
    #if DEBUG
      Text(verbatim: "Koecho Debug")
    #endif

    if appState.isInputPanelVisible {
      Button("Cancel Input", action: onCancelInput)
    } else {
      Button("Open Input Panel", action: onOpenPanel)
    }

    Menu("Auto-run on Confirm") {
      AutoRunScriptMenuContent(
        scriptSettings: appState.settings.script,
        onSelect: appState.selectAutoRunScript)
    }
    .labelStyle(.titleAndIcon)
    .disabled(panelActions.autoRunSelectionDisabled)

    recognitionLanguageMenu(panelActions: panelActions)

    Button("Copy Last Content") {
      copyLastContentToClipboard()
    }
    .disabled(contentToCopy == nil)

    Divider()

    Button("Settings...") {
      openWindow(id: "settings")
      Task { @MainActor in
        await bringSettingsWindowToFront()
      }
    }

    Divider()

    Button("Quit Koecho", action: onQuit)
  }

  var contentToCopy: String? {
    appState.lastContent ?? historyStore.entries.first?.text
  }

  @discardableResult
  func copyLastContentToClipboard(using pasteboard: NSPasteboard = .general) -> Bool {
    guard let contentToCopy else { return false }
    pasteboard.clearContents()
    return pasteboard.setString(contentToCopy, forType: .string)
  }

  /// LSUIElement apps can open Settings behind another app after the menu
  /// dismisses, so bump the level while activating the new window.
  @MainActor
  private func bringSettingsWindowToFront() async {
    // Let menu dismissal and window creation settle before looking up the window.
    try? await Task.sleep(for: .milliseconds(100))
    let settingsWindow = NSApplication.shared.windows
      .first { $0.identifier?.rawValue.contains("settings") == true }
    settingsWindow?.level = .floating
    settingsWindow?.makeKeyAndOrderFront(nil)
    NSApplication.shared.activate()
    settingsWindow?.level = .normal
  }

  @ViewBuilder
  private func recognitionLanguageMenu(panelActions: InputPanelState.AvailableActions) -> some View {
    if Self.shouldShowRecognitionLanguageMenu(
      appState: appState,
      downloadedLocales: downloadedLocales
    ) {
      let currentKey = SpeechLocale.normalizationKey(
        appState.settings.voiceInput.speechAnalyzerLocale
      )
      Menu("Recognition Language") {
        ForEach(downloadedLocales) { locale in
          Button {
            onSwitchLanguage(locale.identifier)
          } label: {
            if locale.normalizedKey == currentKey {
              Text("✓ \(locale.displayName)")
            } else {
              Text("  \(locale.displayName)")
            }
          }
        }
      }
      .disabled(panelActions.recognitionDisabled)
    }
  }

  static func shouldShowRecognitionLanguageMenu(
    appState: AppState,
    downloadedLocales: [LocaleItem]
  ) -> Bool {
    return appState.settings.voiceInput.isVoiceInputEnabled
      && downloadedLocales.count >= 2
  }
}

#Preview("Default") {
  let defaults = UserDefaults(suiteName: "preview-menuBar-default")!
  let settings = KoechoCore.Settings(defaults: defaults)
  settings.voiceInput.isVoiceInputEnabled = true
  let appState = AppState(settings: settings)
  let dir = FileManager.default.temporaryDirectory
    .appendingPathComponent("preview-menuBar")
  try? FileManager.default.removeItem(at: dir)
  let store = HistoryStore(directoryURL: dir)
  return MenuBarContent(
    appState: appState,
    historyStore: store,
    downloadedLocales: [],
    onOpenPanel: {},
    onCancelInput: {},
    onSwitchLanguage: { _ in },
    onQuit: {}
  )
  .frame(width: 250, height: 300)
}
