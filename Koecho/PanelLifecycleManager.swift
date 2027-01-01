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

  func show(from frontmostApplication: NSRunningApplication?, duckVolume: Bool = true) {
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
    if duckVolume {
      ducker.duck()
    }
    panel.makeKeyAndOrderFront(nil)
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

  func duckVolumeForVoiceInput() {
    if appState.settings.voiceInput.isVoiceInputEnabled { ducker.duck() }
  }

  func finishRestoringVolume() async {
    await ducker.finishRestoring()
  }

  func hide() {
    panel.orderOut(nil)
  }
}
