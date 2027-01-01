import AppKit
import KoechoCore
import KoechoPlatform

@MainActor
final class PanelLifecycleManager {
  private let appState: AppState
  private let selectedTextReader: any SelectedTextReading
  private let ducker: any VolumeDucking
  private let panel: InputPanel

  init(
    appState: AppState,
    selectedTextReader: any SelectedTextReading,
    ducker: any VolumeDucking,
    panel: InputPanel
  ) {
    self.appState = appState
    self.selectedTextReader = selectedTextReader
    self.ducker = ducker
    self.panel = panel
  }

  func show(from frontmostApplication: NSRunningApplication?) {
    appState.discardScriptUndo()

    if let app = frontmostApplication,
      let result = selectedTextReader.read(from: app.processIdentifier)
    {
      appState.setInputText(result.text)
    } else {
      appState.setInputText("")
    }
    appState.errorMessage = nil
    appState.voiceInputNotice = nil
    revealPanel()
  }

  func clearState() {
    appState.discardScriptUndo()
    ducker.restore()
    appState.setInputText("")
    appState.hasMarkedInputText = false
    appState.errorMessage = nil
    appState.voiceInputNotice = nil
    appState.voiceEngineStatus = nil
    appState.promptText = ""
    appState.volatilePromptText = ""
    appState.pendingReplacementPattern = nil
  }

  func revealPanel() {
    ducker.openPanel(voiceInputEnabled: appState.settings.voiceInput.isVoiceInputEnabled)
    panel.makeKeyAndOrderFront(nil)
  }

  func setVoiceInputEnabled(_ enabled: Bool) {
    ducker.setVoiceInputEnabled(enabled)
  }

  func finishRestoringVolume() async {
    await ducker.finishRestoring()
  }

  func hide() {
    panel.orderOut(nil)
  }
}
