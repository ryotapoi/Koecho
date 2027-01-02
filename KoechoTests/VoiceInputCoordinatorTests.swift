import AppKit
import Foundation
import KoechoCore
import KoechoPlatform
import KoechoTestSupport
import SwiftUI
import Testing

@testable import Koecho

@MainActor
@Suite(.failOnUnexpectedAppInput, .timeLimit(.minutes(1)))
struct VoiceInputCoordinatorTests {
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

  @Test func voiceButtonShowsPreparationUntilTheFirstSound() {
    let (coordinator, appState, _, engine) = makeCoordinator()
    appState.settings.voiceInput.isVoiceInputEnabled = true
    coordinator.startEngine()
    #expect(appState.voiceReadiness == .preparing)
    engine.delegate?.voiceInputDidReceiveFirstSound()
    #expect(appState.voiceReadiness == .ready)
    engine.delegate?.voiceInput(didEncounterError: .noAudioInputDevice)
    #expect(appState.voiceReadiness == .off)
  }

  @Test(arguments: ["", "typed"])
  func reopeningTheMicrophoneTracksRestartRegardlessOfBodyText(text: String) async {
    let (coordinator, appState, _, engine) = makeRestartableCoordinator(inputText: text)
    coordinator.startEngine()
    coordinator.voiceInputDidReceiveFirstSound()
    engine.onRestart = { #expect(appState.voiceReadiness == .restarting) }

    coordinator.handleTextChanged()
    await coordinator.restartTranscriberTask?.value
    #expect(engine.restartTranscriberCallCount == 1)

    coordinator.voiceInputDidReceiveFirstSound()
    #expect(appState.voiceReadiness == .ready)
  }

  @Test func deletingTheRemainingBodyDuringRestartShowsPreparation() async {
    let (coordinator, appState, textView, engine) = makeRestartableCoordinator(inputText: "ab")
    coordinator.startEngine()
    coordinator.voiceInputDidReceiveFirstSound()

    func editBody(_ text: String) {
      textView.string = text
      textView.finalizedString = text
      appState.setInputText(text)
      coordinator.handleTextChanged()
    }

    func expectDisplayedPlaceholder(_ placeholder: String) {
      var editor: VoiceInputTextView?
      let content = InputPanelContent(
        appState: appState, onExecuteScript: { _ in }, onConfirm: {}, onSwitchEngine: {},
        onCancelPrompt: {}, onTextViewCreated: { editor = $0 })
      let host = NSHostingView(rootView: content)
      host.frame = NSRect(x: 0, y: 0, width: 350, height: 180)
      host.layoutSubtreeIfNeeded()
      #expect(editor?.string == "")
      #expect(editor?.placeholder == placeholder)
    }

    engine.onRestart = {
      let content = InputPanelContent(
        appState: appState, onExecuteScript: { _ in }, onConfirm: {}, onSwitchEngine: {},
        onCancelPrompt: {})
      #expect(!content.toolbar(availableWidth: 350).isAwaitingFirstSound)
      editBody("")
      expectDisplayedPlaceholder(String(localized: "Preparing…"))
    }

    editBody("a")
    await coordinator.restartTranscriberTask?.value
    #expect(engine.restartTranscriberCallCount == 1)
    expectDisplayedPlaceholder(String(localized: "Preparing…"))

    coordinator.voiceInputDidReceiveFirstSound()
    expectDisplayedPlaceholder(String(localized: "Listening…"))
  }

  @Test(arguments: [(true, VoiceReadiness.preparing), (false, .off)])
  func editingAfterAnErrorShowsPreparationWhileVoiceInputReturns(
    succeeds: Bool, readiness: VoiceReadiness
  ) async {
    let (coordinator, appState, _, engine) = makeRestartableCoordinator(
      inputText: "typed", restartResult: succeeds)
    coordinator.startEngine()
    engine.emitError(.recognitionEnded)
    #expect(appState.voiceReadiness == .off)
    engine.onRestart = { #expect(appState.voiceReadiness == .preparing) }

    coordinator.handleTextChanged()
    await coordinator.restartTranscriberTask?.value

    #expect(engine.restartTranscriberCallCount == 1)
    #expect(appState.voiceReadiness == readiness)
  }

  @Test func preparationEndsWhenVoiceInputStopsBeforeAnySound() async {
    let (coordinator, appState, _, engine) = makeCoordinator()
    appState.settings.voiceInput.isVoiceInputEnabled = true
    coordinator.startEngine()
    await coordinator.stopEngine()
    #expect(appState.voiceReadiness == .off)

    coordinator.startEngine()
    engine.delegate?.voiceInput(didEncounterError: .noAudioInputDevice)
    #expect(appState.voiceReadiness == .off)

    coordinator.startEngine()
    coordinator.cancelEngine()
    #expect(appState.voiceReadiness == .off)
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

  @Test func switchEngineSyncsAppStateInputText() async {
    let (coordinator, appState, mockTV, _) = makeCoordinator(inputText: "hello")
    appState.advanceInputPanel(.openWithHotkey(UUID()))
    mockTV.finalizedString = "hello world"
    mockTV.selectedRangeValue = NSRange(location: 11, length: 0)

    await coordinator.switchEngine()

    #expect(appState.inputText == "hello world")
    #expect(coordinator.voiceInsertionPoint == 11)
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

  @Test func resetStateClearsLocalFinalization() {
    let (coordinator, _, view, _) = makeCoordinator()
    coordinator.recordLocalFinalization()
    coordinator.voiceInput(didUpdateVolatile: "stale")
    #expect(view.setVolatileTextCalls.isEmpty)

    coordinator.resetState()
    coordinator.voiceInput(didUpdateVolatile: "fresh")
    #expect(view.setVolatileTextCalls.count == 1)
  }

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

  @Test func handleCursorMovedFinalizesVolatile() {
    let (coordinator, _, mockTV, _) = makeCoordinator(inputText: "hello")
    mockTV.volatileRange = NSRange(location: 5, length: 6)
    mockTV.string = "hello world"
    mockTV.finalizedString = "hello"

    coordinator.handleCursorMoved(3)

    #expect(mockTV.finalizeVolatileTextCallCount == 1)

  }

  @Test func handleCursorMovedThenVolatileIsSuppressed() {
    let (coordinator, _, mockTV, _) = makeCoordinator(inputText: "hello")
    mockTV.string = "hello world"
    mockTV.finalizedString = "hello"
    mockTV.volatileRange = NSRange(location: 5, length: 6)

    coordinator.handleCursorMoved(3)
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

  @Test(arguments: [false, true])
  func editAfterRestartListensAgainOnlyWhenVoiceWasHeard(hearsVoice: Bool) async {
    let (coordinator, _, _, engine) = makeRestartableCoordinator()
    coordinator.handleTextChanged()
    await coordinator.restartTranscriberTask?.value
    coordinator.voiceInputDidReceiveFirstSound()
    if hearsVoice { coordinator.voiceInputDidHearVoice() }

    coordinator.handleTextChanged()
    await coordinator.restartTranscriberTask?.value
    #expect(engine.restartTranscriberCallCount == (hearsVoice ? 2 : 1))

    coordinator.handleTextChanged()
    await coordinator.restartTranscriberTask?.value
    #expect(engine.restartTranscriberCallCount == (hearsVoice ? 2 : 1))
  }

  private func makeEditorCoordinator(
    engines: [MockRestartableVoiceInputEngine]
  ) -> (VoiceInputCoordinator, AppState, VoiceInputTextView) {
    let appState = makeTestAppState()
    appState.advanceInputPanel(.openWithHotkey(UUID()))
    var remaining = engines
    let coordinator = makeTestVoiceCoordinator(appState: appState) {
      remaining.count > 1 ? remaining.removeFirst() : remaining[0]
    }
    let textView = VoiceInputTextView()
    coordinator.textView = textView
    coordinator.startEngine()
    return (coordinator, appState, textView)
  }

  @Test(arguments: [true, false])
  func quickRecognitionChangeKeepsSpeechFromTheStoppingSession(turnsOffFirst: Bool) async throws {
    let oldEngine = MockRestartableVoiceInputEngine()
    let newEngine = MockRestartableVoiceInputEngine()
    let (coordinator, appState, textView) = makeEditorCoordinator(engines: [oldEngine, newEngine])
    let stopStarted = AsyncStream<Void>.makeStream()
    let finishStop = AsyncStream<Void>.makeStream()
    oldEngine.onStop = {
      stopStarted.continuation.yield(())
      for await _ in finishStop.stream { break }
    }

    appState.settings.voiceInput.isVoiceInputEnabled = !turnsOffFirst
    let first = Task {
      if turnsOffFirst { await coordinator.disableEngine() } else { await coordinator.switchEngine() }
    }
    for await _ in stopStarted.stream { break }
    appState.settings.voiceInput.isVoiceInputEnabled = true
    let second = Task { await coordinator.switchEngine() }
    await Task.yield()
    oldEngine.delegate?.voiceInput(didFinalize: "last words")
    finishStop.continuation.yield(())
    await first.value
    await second.value

    #expect(textView.string == "last words")
    #expect(appState.inputText == "last words")
    #expect(oldEngine.stopCallCount == 1)
    #expect(newEngine.state == .listening)
    newEngine.delegate?.voiceInput(didFinalize: " and more")
    #expect(appState.inputText == "last words and more")
  }

  @Test(arguments: [true, false])
  func promptPreviewSurvivesRecognitionStopWithoutFinal(turnsBackOn: Bool) async {
    let oldEngine = MockRestartableVoiceInputEngine()
    let newEngine = MockRestartableVoiceInputEngine()
    let (coordinator, appState, _) = makeEditorCoordinator(engines: [oldEngine, newEngine])
    coordinator.currentVoiceTarget = .prompt
    coordinator.voiceInput(didUpdateVolatile: "spoken")

    appState.settings.voiceInput.isVoiceInputEnabled = turnsBackOn
    if turnsBackOn { await coordinator.switchEngine() } else { await coordinator.disableEngine() }

    #expect(appState.promptText == "spoken")
    #expect(appState.volatilePromptText.isEmpty)
    guard turnsBackOn else { return }
    newEngine.delegate?.voiceInput(didUpdateVolatile: " next")
    #expect(appState.promptText + appState.volatilePromptText == "spoken next")
  }

  @Test(arguments: [true, false])
  func previewShownBeforeScheduledRestartStaysInItsField(inPrompt: Bool) async {
    let engine = MockRestartableVoiceInputEngine()
    let (coordinator, appState, textView) = makeEditorCoordinator(engines: [engine])
    coordinator.currentVoiceTarget = inPrompt ? .prompt : .textEditor

    coordinator.handleTextChanged()
    coordinator.voiceInput(didUpdateVolatile: "first")
    await coordinator.restartTranscriberTask?.value
    coordinator.voiceInput(didUpdateVolatile: "second")

    let shown = inPrompt ? appState.promptText + appState.volatilePromptText : textView.string
    #expect(shown == "firstsecond")
  }

  @Test(arguments: [true, false])
  func failedSessionKeepsShownSpeechAndReleasesItsDestination(inPrompt: Bool) async {
    let engine = MockRestartableVoiceInputEngine()
    let (coordinator, appState, textView) = makeEditorCoordinator(engines: [engine])
    coordinator.currentVoiceTarget = inPrompt ? .prompt : .textEditor
    coordinator.voiceInput(didUpdateVolatile: "first")
    engine.emitError(.microphoneAccessDenied)

    coordinator.currentVoiceTarget = inPrompt ? .textEditor : .prompt
    engine.start()
    coordinator.voiceInput(didFinalize: "second")

    #expect(textView.string == (inPrompt ? "second" : "first"))
    #expect(appState.promptText + appState.volatilePromptText == (inPrompt ? "first" : "second"))
  }
}
