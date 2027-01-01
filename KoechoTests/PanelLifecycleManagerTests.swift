import AppKit
import Foundation
import KoechoCore
import KoechoPlatform
import Testing

@testable import Koecho

@MainActor
@Suite(.failOnUnexpectedAppInput)
struct PanelLifecycleManagerTests {
  private func makeManager(
    selectedTextResult: SelectedTextResult? = nil
  ) -> (PanelLifecycleManager, AppState, MockSelectedTextReader, MockVolumeDucker, InputPanel) {
    let appState = makeTestAppState()

    let reader = MockSelectedTextReader()
    reader.resultToReturn = selectedTextResult

    let ducker = MockVolumeDucker()

    let panel = TestInputPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200))

    let manager = PanelLifecycleManager(
      appState: appState,
      selectedTextReader: reader,
      ducker: ducker,
      panel: panel
    )

    return (manager, appState, reader, ducker, panel)
  }

  @Test func showReadsSelectedText() {
    let result = SelectedTextResult(text: "hello")
    let (manager, appState, _, _, panel) = makeManager(selectedTextResult: result)
    defer { manager.hide() }

    manager.show(from: NSRunningApplication.current)
    expectVisibleWithoutTakingFocus(panel)

    #expect(appState.inputText == "hello")
  }

  @Test func showSetsEmptyInputWhenReaderReturnsNil() {
    let (manager, appState, _, _, _) = makeManager(selectedTextResult: nil)
    appState.setInputText("previous input")

    manager.show(from: NSRunningApplication.current)

    #expect(appState.inputText == "")
  }

  @Test func showWithVoiceEnabledDucksVolume() {
    let (manager, appState, _, ducker, _) = makeManager()
    appState.settings.voiceInput.isVoiceInputEnabled = true

    manager.show(from: NSRunningApplication.current)

    #expect(ducker.duckCallCount == 1)
  }

  @Test func showWithVoiceDisabledSkipsDucking() {
    let (manager, appState, _, ducker, _) = makeManager()

    appState.settings.voiceInput.isVoiceInputEnabled = false
    manager.show(from: NSRunningApplication.current)

    #expect(ducker.duckCallCount == 0)
  }

  @Test func showClearsErrorMessage() {
    let (manager, appState, _, _, _) = makeManager()
    appState.errorMessage = "some error"

    manager.show(from: NSRunningApplication.current)

    #expect(appState.errorMessage == nil)
  }

  @Test func clearStateResetsPanelContentAndStatus() {
    let (manager, appState, _, _, _) = makeManager()
    appState.setInputText("hello")
    appState.errorMessage = "error"
    appState.voiceEngineStatus = "Listening"
    appState.promptText = "prompt"
    appState.volatilePromptText = "volatile"
    appState.pendingReplacementPattern = "pattern"

    manager.clearState()

    #expect(appState.inputText == "")
    #expect(appState.errorMessage == nil)
    #expect(appState.voiceEngineStatus == nil)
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
