import AppKit
import Foundation
import KoechoCore
import KoechoPlatform
import Testing

@testable import Koecho

@MainActor
@Suite struct PanelLifecycleManagerTests {
  private func makeManager(
    selectedTextResult: SelectedTextResult? = nil
  ) -> (PanelLifecycleManager, AppState, MockSelectedTextReader, MockVolumeDucker, InputPanel) {
    let appState = makeTestAppState()

    let reader = MockSelectedTextReader()
    reader.resultToReturn = selectedTextResult

    let ducker = MockVolumeDucker()

    let panel = InputPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200))

    let manager = PanelLifecycleManager(
      appState: appState,
      selectedTextReader: reader,
      ducker: ducker,
      panel: panel
    )

    return (manager, appState, reader, ducker, panel)
  }

  // MARK: - show

  @Test func showReadsSelectedText() {
    let result = SelectedTextResult(text: "hello")
    let (manager, appState, _, _, _) = makeManager(selectedTextResult: result)

    manager.show(from: NSRunningApplication.current)

    #expect(appState.inputText == "hello")
  }

  @Test func showSetsEmptyInputWhenReaderReturnsNil() {
    let (manager, appState, _, _, _) = makeManager(selectedTextResult: nil)
    appState.setInputText("previous input")

    manager.show(from: NSRunningApplication.current)

    #expect(appState.inputText == "")
  }

  @Test func showCallsDuckerDuck() {
    let (manager, _, _, ducker, _) = makeManager()

    manager.show(from: NSRunningApplication.current)

    #expect(ducker.duckCallCount == 1)
  }

  @Test func showCanSkipVolumeDucking() {
    let (manager, appState, _, ducker, _) = makeManager()

    manager.show(from: NSRunningApplication.current, duckVolume: false)

    #expect(appState.isInputPanelVisible == true)
    #expect(ducker.duckCallCount == 0)
  }

  @Test func showResetsIsRunningScript() {
    let (manager, appState, _, _, _) = makeManager()
    appState.isRunningScript = true

    manager.show(from: NSRunningApplication.current)

    #expect(appState.isRunningScript == false)
  }

  @Test func showClearsErrorMessage() {
    let (manager, appState, _, _, _) = makeManager()
    appState.errorMessage = "some error"

    manager.show(from: NSRunningApplication.current)

    #expect(appState.errorMessage == nil)
  }

  // MARK: - clearState

  @Test func clearStateResetsAllAppStateProperties() {
    let (manager, appState, _, _, _) = makeManager()
    appState.setInputText("hello")
    appState.isInputPanelVisible = true
    appState.errorMessage = "error"
    appState.voiceEngineStatus = "Listening"
    appState.isRunningScript = true
    appState.promptScript = Script(name: "Prompt", scriptPath: "cat", requiresPrompt: true)
    appState.promptText = "prompt"
    appState.volatilePromptText = "volatile"
    appState.pendingReplacementPattern = "pattern"

    manager.clearState()

    #expect(appState.inputText == "")
    #expect(appState.isInputPanelVisible == false)
    #expect(appState.errorMessage == nil)
    #expect(appState.voiceEngineStatus == nil)
    #expect(appState.isRunningScript == false)
    #expect(appState.promptScript == nil)
    #expect(appState.promptText == "")
    #expect(appState.volatilePromptText == "")
    #expect(appState.pendingReplacementPattern == nil)
  }

  @Test func clearStateCallsDuckerRestore() {
    let (manager, _, _, ducker, _) = makeManager()

    manager.clearState()

    #expect(ducker.restoreCallCount == 1)
  }

}
