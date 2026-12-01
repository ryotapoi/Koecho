import AppKit
import Foundation
import KoechoCore
import KoechoPlatform
import Testing

@testable import Koecho

@MainActor
@Suite(.timeLimit(.minutes(1))) struct VoiceInputCoordinatorTests {
  private func makeCoordinator(
    inputText: String = "",
    isInputPanelVisible: Bool = true
  ) -> (VoiceInputCoordinator, AppState, MockTextViewOperating, MockVoiceInputEngine) {
    let appState = makeTestAppState()
    if isInputPanelVisible { appState.advanceInputPanel(.openWithHotkey(UUID())) }
    appState.setInputText(inputText)

    let mockEngine = MockVoiceInputEngine()
    let coordinator = makeTestVoiceCoordinator(
      appState: appState,
      makeEngine: { mockEngine }
    )

    let mockTV = MockTextViewOperating()
    mockTV.string = inputText
    mockTV.finalizedString = inputText
    coordinator.textView = mockTV

    return (coordinator, appState, mockTV, mockEngine)
  }

  private func makeRestartableCoordinator(
    inputText: String = "",
    isInputPanelVisible: Bool = true,
    restartResult: Bool = true
  ) -> (VoiceInputCoordinator, AppState, MockTextViewOperating, MockRestartableVoiceInputEngine) {
    let appState = makeTestAppState()
    if isInputPanelVisible { appState.advanceInputPanel(.openWithHotkey(UUID())) }
    appState.setInputText(inputText)

    let mockEngine = MockRestartableVoiceInputEngine()
    mockEngine.restartResult = restartResult
    let coordinator = makeTestVoiceCoordinator(
      appState: appState,
      makeEngine: { mockEngine }
    )

    let mockTV = MockTextViewOperating()
    mockTV.string = inputText
    mockTV.finalizedString = inputText
    coordinator.textView = mockTV

    return (coordinator, appState, mockTV, mockEngine)
  }

  @Test func audioConversionNoticeReachesPanelWithoutStoppingInput() {
    let (coordinator, appState, _, engine) = makeCoordinator()
    appState.settings.voiceInput.isVoiceInputEnabled = true
    coordinator.voiceInput(didUpdateNotice: .audioConversionFailure)
    #expect(appState.voiceInputNotice == String(localized: "Audio conversion failed. Voice input will continue."))
    #expect(appState.errorMessage == nil)
    #expect(engine.stopCallCount == 0)
  }

  @Test func microphoneNoticeEndsWithVoiceLifecycle() async {
    let (coordinator, appState, _, _) = makeCoordinator()
    appState.settings.voiceInput.isVoiceInputEnabled = true
    coordinator.voiceInput(didUpdateNotice: .microphoneFallback)
    #expect(appState.voiceInputNotice != nil)
    coordinator.prepareForShow()
    #expect(appState.voiceInputNotice == nil)
    coordinator.voiceInput(didUpdateNotice: .microphoneFallback)
    await coordinator.switchEngine()
    #expect(appState.voiceInputNotice == nil)
    coordinator.voiceInput(didUpdateNotice: .microphoneFallback)
    appState.settings.voiceInput.isVoiceInputEnabled = false
    await coordinator.disableEngine()
    coordinator.voiceInput(didUpdateNotice: .microphoneFallback)
    #expect(appState.voiceInputNotice == nil)
    appState.settings.voiceInput.isVoiceInputEnabled = true
    coordinator.voiceInput(didUpdateNotice: .microphoneFallback)
    coordinator.cancelEngine()
    #expect(appState.voiceInputNotice == nil)
    appState.advanceInputPanel(.escape)
    coordinator.voiceInput(didUpdateNotice: .microphoneFallback)
    #expect(appState.voiceInputNotice == nil)
  }

  // MARK: - Engine lifecycle

  @Test func finalizedVoiceEditInvalidatesScriptUndo() {
    let (coordinator, appState, _, _) = makeCoordinator(inputText: "after")
    coordinator.moveVoiceInsertionPoint(toEndOf: "after")
    appState.offerScriptUndo(restoring: "before")

    coordinator.voiceInput(didFinalize: " voice")

    #expect(appState.inputText == "after voice")
    #expect(appState.scriptUndoText == nil)
  }

  @Test func startEngineCallsEngineStart() {
    let (coordinator, _, _, mockEngine) = makeCoordinator()

    coordinator.startEngine()

    #expect(mockEngine.startCallCount == 1)
  }

  @Test func stopEngineSuppressesAutoReplacementUntilStopCompletes() async throws {
    let (coordinator, appState, _, engine) = makeCoordinator()
    appState.settings.replacement.isAutoReplacementEnabled = true
    var replacementCalls = 0
    coordinator.onReplacementInput = { replacementCalls += 1 }
    let finishStop = AsyncStream<Void>.makeStream()
    engine.onStop = {
      for await _ in finishStop.stream { break }
    }

    let stopTask = Task { await coordinator.stopEngine() }
    defer { finishStop.continuation.finish() }
    for _ in 0..<100 where engine.stopCallCount == 0 {
      await Task.yield()
    }
    try #require(engine.stopCallCount == 1, "Engine stop request did not start")

    #expect(coordinator.isStoppingEngine)
    #expect(engine.stopCallCount == 1)
    coordinator.voiceInput(didFinalize: "first")
    #expect(appState.inputText == "first")
    #expect(replacementCalls == 0)

    finishStop.continuation.yield(())
    await stopTask.value
    #expect(!coordinator.isStoppingEngine)
    coordinator.voiceInput(didFinalize: " second")
    #expect(replacementCalls == 1)
  }

  @Test func cancelEngineCallsEngineCancel() {
    let (coordinator, _, _, mockEngine) = makeCoordinator()

    coordinator.cancelEngine()

    #expect(mockEngine.cancelCallCount == 1)
  }

  // MARK: - prepareForShow

  @Test func prepareForShowResetsState() {
    let (coordinator, appState, view, _) = makeCoordinator(inputText: "hello")
    coordinator.handleCursorMoved(3)
    coordinator.currentVoiceTarget = .prompt
    coordinator.recordLocalFinalization()

    coordinator.prepareForShow()

    #expect(coordinator.voiceInsertionPoint == (appState.inputText as NSString).length)
    #expect(coordinator.currentVoiceTarget == .textEditor)
    coordinator.voiceInput(didUpdateVolatile: " fresh")
    #expect(view.setVolatileTextCalls.count == 1)
  }

  // MARK: - switchEngine

  @Test func switchEngineSyncsAppStateInputText() async {
    let (coordinator, appState, mockTV, _) = makeCoordinator(inputText: "hello")
    appState.advanceInputPanel(.openWithHotkey(UUID()))
    mockTV.finalizedString = "hello world"
    mockTV.selectedRangeValue = NSRange(location: 11, length: 0)

    await coordinator.switchEngine()

    #expect(appState.inputText == "hello world")
    #expect(coordinator.voiceInsertionPoint == 11)
  }

  // MARK: - disableEngine

  @Test func reenabledSessionSurvivesPreviousDisableCompletion() async {
    let suiteName = "test-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let appState = AppState(settings: Settings(defaults: defaults))
    appState.advanceInputPanel(.openWithHotkey(UUID()))
    appState.setInputText("base")
    let oldEngine = MockVoiceInputEngine()
    let newEngine = MockVoiceInputEngine()
    var isInitialEngine = true
    let coordinator = makeTestVoiceCoordinator(appState: appState) {
      defer { isInitialEngine = false }
      return isInitialEngine ? oldEngine : newEngine
    }
    let textView = VoiceInputTextView()
    textView.replaceText("base", selecting: NSRange(location: 4, length: 0))
    coordinator.textView = textView
    coordinator.startEngine()

    let stopStarted = AsyncStream<Void>.makeStream()
    let finishStop = AsyncStream<Void>.makeStream()
    defer {
      stopStarted.continuation.finish()
      finishStop.continuation.finish()
    }
    var isFirstStop = true
    oldEngine.onStop = {
      // SpeechAnalyzerEngine returns immediately when stop is already in progress.
      guard isFirstStop else { return }
      isFirstStop = false
      stopStarted.continuation.yield(())
      for await _ in finishStop.stream { break }
    }

    appState.settings.voiceInput.isVoiceInputEnabled = false
    let disableTask = Task { await coordinator.disableEngine() }
    for await _ in stopStarted.stream { break }
    appState.settings.voiceInput.isVoiceInputEnabled = true
    await coordinator.switchEngine()

    #expect(newEngine.state == .listening)
    newEngine.delegate?.voiceInput(didFinalize: " new")
    newEngine.delegate?.voiceInput(didUpdateVolatile: " draft")
    coordinator.recordLocalFinalization()
    let selection = textView.selectedRange()
    let insertionPoint = coordinator.voiceInsertionPoint
    #expect(textView.string == "base new draft")
    #expect(textView.volatileRange == NSRange(location: 8, length: 6))
    #expect(appState.inputText == "base new")


    finishStop.continuation.yield(())
    await disableTask.value

    #expect(textView.string == "base new draft")
    #expect(textView.volatileRange == NSRange(location: 8, length: 6))
    #expect(appState.inputText == "base new")

    #expect(textView.selectedRange() == selection)
    #expect(coordinator.voiceInsertionPoint == insertionPoint)
    #expect(newEngine.state == .listening)
    newEngine.delegate?.voiceInput(didFinalize: " next")
    #expect(textView.string == "base new draft")
    #expect(appState.inputText == "base new")
  }

  @Test func disableEnginePreservesFollowingRepeatedSpeech() async {
    let (coordinator, _, mockTV, _) = makeCoordinator()
    coordinator.voiceInput(didFinalize: "hello.")
    #expect(mockTV.insertFinalizedTextCalls.count == 1)

    await coordinator.disableEngine()
    coordinator.voiceInput(didFinalize: "hello.")

    #expect(mockTV.insertFinalizedTextCalls.count == 2)
    #expect(mockTV.insertFinalizedTextCalls[1].text == "hello.")
  }

  @Test func disableEngineAllowsNextTranscriberRestart() async {
    let (coordinator, _, _, engine) = makeRestartableCoordinator()
    coordinator.handleTextChanged()
    await coordinator.restartTranscriberTask?.value
    #expect(engine.restartTranscriberCallCount == 1)

    await coordinator.disableEngine()
    coordinator.handleTextChanged()
    await coordinator.restartTranscriberTask?.value

    #expect(engine.stopCallCount == 1)
    #expect(engine.restartTranscriberCallCount == 2)
  }

  // MARK: - resetState

  @Test func resetStateClearsLocalFinalization() {
    let (coordinator, _, view, _) = makeCoordinator()
    coordinator.recordLocalFinalization()
    coordinator.voiceInput(didUpdateVolatile: "stale")
    #expect(view.setVolatileTextCalls.isEmpty)

    coordinator.resetState()
    coordinator.voiceInput(didUpdateVolatile: "fresh")
    #expect(view.setVolatileTextCalls.count == 1)
  }

  // MARK: - VoiceInputDelegate: didFinalize

  @Test func didFinalizeInsertsText() {
    let (coordinator, appState, mockTV, _) = makeCoordinator(inputText: "")

    coordinator.voiceInput(didFinalize: "hello")

    #expect(mockTV.insertFinalizedTextCalls.count == 1)
    #expect(mockTV.insertFinalizedTextCalls[0].text == "hello")
    #expect(mockTV.string == "hello")
    #expect(appState.inputText == "hello")
    #expect(coordinator.voiceInsertionPoint == 5)
  }

  @Test func didFinalizeSkipsWhenNotVisible() {
    let (coordinator, _, mockTV, _) = makeCoordinator(
      inputText: "",
      isInputPanelVisible: false
    )
    coordinator.voiceInput(didFinalize: "hello")

    #expect(mockTV.insertFinalizedTextCalls.isEmpty)
    #expect(mockTV.string == "")
  }

  @Test func didFinalizeUpdatesReplacementInput() {
    let (coordinator, appState, _, _) = makeCoordinator(inputText: "")
    appState.settings.replacement.isAutoReplacementEnabled = true
    var autoReplacementCalled = false
    coordinator.onReplacementInput = { autoReplacementCalled = true }

    coordinator.voiceInput(didFinalize: "hello")

    #expect(autoReplacementCalled)
  }

  @Test func didFinalizeUpdatesCandidatesWhenAutoReplacementDisabled() {
    let (coordinator, appState, _, _) = makeCoordinator(inputText: "")
    appState.settings.replacement.isAutoReplacementEnabled = false
    var autoReplacementCalled = false
    coordinator.onReplacementInput = { autoReplacementCalled = true }

    coordinator.voiceInput(didFinalize: "hello")

    #expect(autoReplacementCalled)
  }

  @Test func didFinalizeClearsPromptVolatileTextWhenTargetIsPrompt() {
    let (coordinator, appState, _, _) = makeCoordinator(inputText: "")
    coordinator.currentVoiceTarget = .prompt
    appState.volatilePromptText = "hel"

    coordinator.voiceInput(didFinalize: "hello")

    #expect(appState.promptText == "hello")
    #expect(appState.volatilePromptText == "")
  }

  @Test func didUpdateVolatileSetsPromptVolatileTextWhenTargetIsPrompt() {
    let (coordinator, appState, mockTV, _) = makeCoordinator(inputText: "")
    coordinator.currentVoiceTarget = .prompt

    coordinator.voiceInput(didUpdateVolatile: "hel")

    #expect(appState.volatilePromptText == "hel")
    #expect(mockTV.setVolatileTextCalls.isEmpty)
  }

  @Test func consecutiveFinalResultsPreserveRepeatedSpeech() {
    let (coordinator, appState, _, _) = makeCoordinator()

    coordinator.voiceInput(didFinalize: "そうです")
    coordinator.voiceInput(didFinalize: "そうです")

    #expect(appState.inputText == "そうですそうです")
  }

  @Test func repeatedFinalAfterLocalFinalizationIsInserted() async {
    let (coordinator, appState, mockTV, _) = makeRestartableCoordinator()
    mockTV.string = "そうです"
    mockTV.volatileRange = NSRange(location: 0, length: 4)
    coordinator.handleCursorMoved(4)
    await coordinator.restartTranscriberTask?.value

    coordinator.voiceInput(didFinalize: "そうです")

    #expect(appState.inputText == "そうですそうです")
  }

  // MARK: - VoiceInputDelegate: didUpdateVolatile

  @Test func visibleVolatileVoiceTextInvalidatesScriptUndoBeforeFinalization() {
    let (coordinator, appState, _, _) = makeCoordinator(inputText: "after")
    let textView = VoiceInputTextView()
    textView.replaceText("after")
    coordinator.textView = textView
    coordinator.moveVoiceInsertionPoint(toEndOf: "after")
    appState.offerScriptUndo(restoring: "before")

    coordinator.voiceInput(didUpdateVolatile: " voice")

    #expect(textView.string == "after voice")
    #expect(textView.volatileRange == NSRange(location: 5, length: 6))
    #expect(appState.inputText == "after")
    #expect(appState.scriptUndoText == nil)
  }

  // MARK: - handleCursorMoved

  @Test func handleCursorMovedFinalizesVolatile() {
    let (coordinator, _, mockTV, _) = makeCoordinator(inputText: "hello")
    mockTV.volatileRange = NSRange(location: 5, length: 6)
    mockTV.string = "hello world"
    mockTV.finalizedString = "hello"
    // The mock engine exercises the generic volatile-text lifecycle.

    coordinator.handleCursorMoved(3)

    #expect(mockTV.finalizeVolatileTextCallCount == 1)

  }

  // MARK: - Volatile updates around a transcriber restart

  @Test func handleCursorMovedThenVolatileIsSuppressed() {
    let (coordinator, _, mockTV, _) = makeCoordinator(inputText: "hello")
    mockTV.string = "hello world"
    mockTV.finalizedString = "hello"
    mockTV.volatileRange = NSRange(location: 5, length: 6)

    coordinator.handleCursorMoved(3)
    // The non-restartable mock leaves restartTranscriberIfNeeded() as a no-op.
    // All volatile updates wait for the restart to finish.
    coordinator.voiceInput(didUpdateVolatile: "replay")

    #expect(mockTV.setVolatileTextCalls.isEmpty)
  }

  @Test func restartTranscriberSuccessAllowsRepeatedVolatileSpeech() async {
    let (coordinator, _, mockTV, engine) = makeRestartableCoordinator()
    mockTV.string = "hello"
    mockTV.volatileRange = NSRange(location: 0, length: 5)
    coordinator.handleCursorMoved(5)
    await coordinator.restartTranscriberTask?.value

    #expect(engine.restartTranscriberCallCount == 1)
    coordinator.voiceInput(didUpdateVolatile: "hello")
    #expect(mockTV.setVolatileTextCalls.count == 1)
  }

  @Test func restartStartedBeforeLocalFinalizationIsReplaced() async throws {
    let (coordinator, appState, _, engine) = makeRestartableCoordinator(
      inputText: "typed ", restartResult: false)
    let textView = VoiceInputTextView()
    textView.replaceText(appState.inputText)
    coordinator.textView = textView
    coordinator.moveVoiceInsertionPoint(toEndOf: appState.inputText)
    textView.onCursorMoved = { [unowned coordinator] position, didMove in
      coordinator.handleCursorMoved(position, didMove: didMove)
    }

    let started = AsyncStream<Void>.makeStream()
    let finish = AsyncStream<Void>.makeStream()
    defer { finish.continuation.finish() }
    engine.onRestart = { [unowned engine] in
      guard engine.restartTranscriberCallCount == 1 else { return }
      started.continuation.yield(())
      for await _ in finish.stream { break }
      engine.delegate?.voiceInputDidAdvancePastPreview()
      engine.restartResult = true
    }

    coordinator.handleTextChanged()
    let firstRestart = try #require(coordinator.restartTranscriberTask)
    for await _ in started.stream { break }

    engine.delegate?.voiceInput(didUpdateVolatile: "hello")
    #expect(textView.volatileRange == NSRange(location: 6, length: 5))
    let selection = NSValue(range: NSRange(location: 11, length: 0))
    textView.setSelectedRanges([selection], affinity: .downstream, stillSelecting: false)
    let cursorRestart = try #require(coordinator.restartTranscriberTask)
    #expect(cursorRestart != firstRestart)

    engine.delegate?.voiceInput(didUpdateVolatile: " suppressed")
    #expect(textView.volatileRange == nil)
    #expect(textView.string == "typed hello")

    finish.continuation.yield(())
    await cursorRestart.value
    #expect(engine.restartTranscriberCallCount == 2)
    engine.delegate?.voiceInput(didUpdateVolatile: " world")

    #expect(textView.string == "typed hello world")
    #expect(textView.volatileRange == NSRange(location: 11, length: 6))
    #expect(appState.inputText == "typed hello")
  }

  @Test func finalDuringRestartIsInsertedAndCompletionDoesNotRestoreWaiting() async {
    let (coordinator, appState, _, engine) = makeRestartableCoordinator()
    let started = AsyncStream<Void>.makeStream()
    let finish = AsyncStream<Void>.makeStream()
    engine.onRestart = {
      started.continuation.yield(())
      for await _ in finish.stream { break }
    }
    coordinator.recordLocalFinalization()
    coordinator.handleTextChanged()
    for await _ in started.stream { break }

    coordinator.voiceInput(didFinalize: "stale")
    #expect(appState.inputText.isEmpty)
    engine.activateNewSession()
    coordinator.voiceInput(didFinalize: "new speech")
    #expect(appState.inputText == "new speech")
    finish.continuation.yield(())
    await coordinator.restartTranscriberTask?.value
    coordinator.voiceInput(didUpdateVolatile: " more")
    #expect(appState.inputText == "new speech")
  }

  @Test func localFinalizationAfterRestartSuppressesThatSession() async {
    let (coordinator, _, mockTV, _) = makeRestartableCoordinator()
    coordinator.recordLocalFinalization()
    coordinator.handleTextChanged()
    await coordinator.restartTranscriberTask?.value
    coordinator.recordLocalFinalization()

    coordinator.voiceInput(didUpdateVolatile: "stale")
    #expect(mockTV.setVolatileTextCalls.isEmpty)
    coordinator.handleTextChanged()
    await coordinator.restartTranscriberTask?.value
    coordinator.voiceInput(didUpdateVolatile: "fresh")
    #expect(mockTV.setVolatileTextCalls.count == 1)
  }

  @Test(arguments: [false, true])
  func resetIgnoresDelayedRestartCompletion(cancelEngine: Bool) async {
    let (coordinator, _, mockTV, engine) = makeRestartableCoordinator()
    let started = AsyncStream<Void>.makeStream()
    let finish = AsyncStream<Void>.makeStream()
    engine.onRestart = {
      started.continuation.yield(())
      for await _ in finish.stream { break }
    }
    coordinator.recordLocalFinalization()
    coordinator.handleTextChanged()
    let restart = coordinator.restartTranscriberTask
    for await _ in started.stream { break }
    if cancelEngine { coordinator.cancelEngine() }
    coordinator.resetState()
    // A new local finalization must not be released by the old completion.
    coordinator.recordLocalFinalization()
    finish.continuation.yield(())
    await restart?.value


    coordinator.voiceInput(didUpdateVolatile: "old result")
    #expect(mockTV.setVolatileTextCalls.isEmpty)
    coordinator.resetState()
    coordinator.voiceInput(didUpdateVolatile: "new text")
    #expect(mockTV.setVolatileTextCalls.count == 1)
  }

  @Test func restartTranscriberFailureAllowsRetry() async {
    let (coordinator, _, _, engine) = makeRestartableCoordinator(restartResult: false)

    coordinator.handleTextChanged()
    await coordinator.restartTranscriberTask?.value
    coordinator.handleTextChanged()
    await coordinator.restartTranscriberTask?.value

    #expect(engine.restartTranscriberCallCount == 2)
  }

  @Test func restartTranscriberRunsOnceForConsecutiveRequests() async {
    let (coordinator, _, _, engine) = makeRestartableCoordinator()

    coordinator.handleTextChanged()
    coordinator.handleTextChanged()
    await coordinator.restartTranscriberTask?.value

    #expect(engine.restartTranscriberCallCount == 1)
  }

}
