import AppKit
import Foundation
import KoechoCore
import KoechoPlatform
import Testing

@testable import Koecho

@MainActor
@Suite(.failOnUnexpectedAppInput)
struct ScriptExecutionServiceTests {
  private func makeService(
    inputText: String = "",
    isInputPanelVisible: Bool = true,
    scriptTimeout: TimeInterval = 30.0,
    makeEngine: @escaping () -> any VoiceInputEngine = { MockVoiceInputEngine() }
  ) -> (ScriptExecutionService, AppState, MockTextViewOperating, VoiceInputCoordinator) {
    let appState = makeTestAppState()
    appState.settings.script.scriptTimeout = scriptTimeout
    if isInputPanelVisible { appState.advanceInputPanel(.openWithHotkey(UUID())) }
    appState.setInputText(inputText)

    let coordinator = makeTestVoiceCoordinator(appState: appState, makeEngine: makeEngine)
    let service = ScriptExecutionService(
      appState: appState,
      makeScriptRunner: { ScriptRunner(timeout: appState.settings.script.scriptTimeout) },
      voiceCoordinator: coordinator
    )
    let mockTV = MockTextViewOperating()
    mockTV.string = inputText
    mockTV.finalizedString = inputText
    coordinator.textView = mockTV
    service.textView = mockTV
    return (service, appState, mockTV, coordinator)
  }

  @Test func confirmationRejectsManualScriptsAndSubmissionOfExistingPrompt() async {
    let engine = MockVoiceInputEngine()
    let (service, state, view, _) = makeService(inputText: "original", makeEngine: { engine })
    let prompt = Script(
      name: "Prompt", scriptPath: "printf '%s' \"$KOECHO_PROMPT\"", requiresPrompt: true)
    let external = Script(name: "External", scriptPath: "printf changed")
    let builtin = Script(id: UUID(), builtin: BuiltinScript(feature: .blockQuote)!)

    let firstAttempt = beginTestConfirmation(in: state)
    await service.execute(builtin)
    await service.execute(external)
    #expect(state.inputText == "original")
    #expect(view.string == "original")
    #expect(engine.stopCallCount == 0)

    failTestConfirmation(firstAttempt, in: state)
    await service.execute(prompt)
    #expect(state.promptScript == prompt)
    state.promptText = "answer"

    let secondAttempt = beginTestConfirmation(in: state)
    await service.execute(prompt)
    #expect(state.promptScript == prompt)
    #expect(state.inputText == "original")
    #expect(engine.stopCallCount == 0)

    failTestConfirmation(secondAttempt, in: state)
    await service.execute(prompt)
    #expect(state.inputText == "answer")
    #expect(state.promptScript == nil)
    #expect(engine.stopCallCount == 1)
  }

  @Test func childHeldPipeTimeoutRestoresManualInputAndAllowsNextRun() async {
    let (service, state, _, _) = makeService(inputText: "original", scriptTimeout: 0.2)
    await service.execute(Script(name: "Pipe holder", scriptPath: "sleep 2 & printf done"))
    #expect(state.inputText == "original")
    #expect(state.errorMessage != nil)
    #expect(!state.inputPanel.isRunningScript)
    await service.execute(Script(name: "Uppercase", scriptPath: "tr a-z A-Z"))
    #expect(state.inputText == "ORIGINAL")
    #expect(state.errorMessage == nil)
    #expect(!state.inputPanel.isRunningScript)
  }

  @Test(arguments: [false, true])
  func customIncludesSpeechFinalizedDuringStopAndKeepsPromptOnlyOnFailure(fails: Bool) async {
    let engine = MockVoiceInputEngine()
    let (service, state, view, voice) = makeService(inputText: "old", makeEngine: { engine })
    view.string = "old draft"
    view.volatileRange = NSRange(location: 3, length: 6)
    let script = Script(
      name: "Prompt", scriptPath: fails ? "exit 1" : "cat; printf '|%s' \"$KOECHO_PROMPT\"",
      requiresPrompt: true)
    await service.execute(script)
    voice.currentVoiceTarget = .prompt
    voice.voiceInput(didFinalize: "make ")
    voice.voiceInput(didUpdateVolatile: "short")
    let entered = AsyncStream<Void>.makeStream()
    let release = AsyncStream<Void>.makeStream()
    engine.onStop = {
      entered.continuation.yield(())
      for await _ in release.stream { break }
    }
    let task = Task { await service.execute(script) }
    for await _ in entered.stream { break }
    #expect(state.inputPanel.isRunningScript)
    voice.voiceInput(didUpdateVolatile: "ignored")
    voice.voiceInput(didFinalize: "shorter")
    #expect(state.promptText + state.volatilePromptText == "make short")
    voice.voiceInput(didFinalize: " text")
    #expect(state.inputText == "old draft")
    release.continuation.yield(())
    await task.value
    let expected = fails ? "old draft" : "old draft|make shorter text"
    #expect(state.inputText == expected)
    #expect(view.string == expected)
    #expect(state.scriptUndoText == (fails ? nil : "old draft"))
    #expect(state.promptScript == (fails ? script : nil))
    #expect(state.promptText == (fails ? "make shorter text" : ""))
    #expect(state.volatilePromptText.isEmpty)
    #expect(engine.state == .listening)
    voice.voiceInput(didFinalize: " new")
    #expect(state.inputText == expected + (fails ? "" : " new"))
    #expect(state.promptText == (fails ? "make shorter text new" : ""))
  }

  @Test func disablingVoiceDuringStopKeepsScriptResultWithoutRestart() async {
    let engine = MockVoiceInputEngine()
    let (service, state, view, voice) = makeService(inputText: "original", makeEngine: { engine })
    let entered = AsyncStream<Void>.makeStream()
    let release = AsyncStream<Void>.makeStream()
    engine.onStop = {
      guard engine.stopCallCount == 1 else { return }
      entered.continuation.yield(())
      for await _ in release.stream { break }
    }
    let task = Task { await service.execute(Script(name: "Upper", scriptPath: "tr a-z A-Z")) }
    for await _ in entered.stream { break }
    state.settings.voiceInput.isVoiceInputEnabled = false
    await voice.disableEngine()
    release.continuation.yield(())
    await task.value
    #expect(state.inputText == "ORIGINAL")
    #expect(view.string == "ORIGINAL")
    #expect(state.scriptUndoText == "original")
    #expect(engine.startCallCount == 0)
  }

  @Test func cancellationDuringStopCannotStartRunnerOrChangeNextSession() async {
    let engine = MockVoiceInputEngine()
    let (service, state, view, voice) = makeService(inputText: "old", makeEngine: { engine })
    let entered = AsyncStream<Void>.makeStream()
    let release = AsyncStream<Void>.makeStream()
    engine.onStop = {
      entered.continuation.yield(())
      for await _ in release.stream { break }
    }
    let task = Task { await service.execute(Script(name: "Old", scriptPath: "echo stale")) }
    for await _ in entered.stream { break }
    state.advanceInputPanel(.escape)
    service.cancelExecution()
    voice.resetState()
    state.advanceInputPanel(.openWithHotkey(UUID()))
    state.setInputText("new")
    view.replaceText("new")
    state.promptText = "new prompt"
    state.offerScriptUndo(restoring: "new undo")
    release.continuation.yield(())
    await task.value
    #expect(state.inputText == "new")
    #expect(state.promptText == "new prompt")
    #expect(state.scriptUndoText == "new undo")
    #expect(!state.inputPanel.isRunningScript)
    #expect(engine.startCallCount == 0)
  }

  @Test func executeWithPromptSetsPromptScript() async {
    let (service, appState, _, _) = makeService(inputText: "hello")
    let script = Script(name: "Test", scriptPath: "cat", requiresPrompt: true)

    await service.execute(script)

    #expect(appState.promptScript == script)
    #expect(appState.inputPanel.isRunningScript == false)
  }

  @Test func executeWithPromptAlreadySetRunsScript() async {
    let (service, appState, _, _) = makeService(inputText: "hello")
    let script = Script(name: "Test", scriptPath: "cat", requiresPrompt: true)
    appState.advanceInputPanel(.showPrompt(script))
    appState.volatilePromptText = "volatile"

    await service.execute(script)

    #expect(appState.promptScript == nil)
    #expect(appState.promptText == "")
    #expect(appState.volatilePromptText == "")
  }

  @Test func executeWithPromptIncludesVolatilePromptText() async throws {
    let (service, appState, _, _) = makeService(inputText: "hello")
    let script = Script(name: "Test", scriptPath: "printf '%s' \"$KOECHO_PROMPT\"", requiresPrompt: true)

    await service.execute(script)
    #expect(appState.promptScript == script)

    appState.promptText = "make "
    appState.volatilePromptText = "short"

    await service.execute(script)

    #expect(appState.inputText == "make short")
    #expect(appState.volatilePromptText == "")
  }

  @Test func executeBuiltinFinalizesVolatileAndSynchronizesTextSelectionAndVoiceInsertion() async {
    let (service, appState, textView, coordinator) = makeService(inputText: "stale")
    textView.string = "one\ntwo"
    textView.finalizedString = "one"
    textView.volatileRange = NSRange(location: 3, length: 4)
    textView.selectedRangeValue = NSRange(location: 0, length: 3)
    let builtin = Script(
      id: UUID(),
      builtin: BuiltinScript(feature: .increaseIndent, indentationWidth: .two)!
    )

    await service.execute(builtin)

    #expect(textView.finalizeVolatileTextCallCount == 1)
    #expect(textView.clearVolatileTextCallCount == 0)
    #expect(textView.replaceTextSelectingCalls.count == 1)
    #expect(textView.replaceTextSelectingCalls[0].text == "  one\ntwo")
    #expect(textView.replaceTextSelectingCalls[0].range == NSRange(location: 0, length: 5))
    #expect(appState.inputText == "  one\ntwo")
    #expect(coordinator.voiceInsertionPoint == 5)
    #expect(appState.errorMessage == nil)
  }

  @Test func executeBuiltinPreservesFollowingRepeatedSpeech() async {
    let engine = MockRestartableVoiceInputEngine()
    let (service, appState, textView, coordinator) = makeService(
      inputText: "one",
      makeEngine: { engine }
    )
    textView.string = "one two"
    textView.finalizedString = "one"
    textView.volatileRange = NSRange(location: 3, length: 4)
    textView.selectedRangeValue = NSRange(location: 0, length: 7)
    let builtin = Script(
      id: UUID(),
      builtin: BuiltinScript(feature: .blockQuote)!
    )

    await service.execute(builtin)
    await coordinator.restartTranscriberTask?.value
    coordinator.voiceInput(didFinalize: " two")

    #expect(engine.restartTranscriberCallCount == 1)
    #expect(appState.inputText == "> one two two")
    #expect(textView.insertFinalizedTextCalls.count == 1)
    #expect(textView.insertFinalizedTextCalls[0].text == " two")
  }

  @Test func executeBuiltinDoesNotUseCustomRunnerFailurePath() async {
    let (service, appState, _, _) = makeService(inputText: "one")
    let builtin = Script(
      id: UUID(),
      builtin: BuiltinScript(feature: .blockQuote)!
    )

    appState.errorMessage = "Previous script failed"
    await service.execute(builtin)

    #expect(appState.inputText == "> one")
    #expect(appState.errorMessage == nil)
  }

  @Test func executeMovesVoiceInsertionPointToEndOfOutput() async {
    let (service, appState, _, coordinator) = makeService(inputText: "hello")
    let script = Script(name: "Test", scriptPath: "tr a-z A-Z")
    appState.errorMessage = "Previous failure"

    await service.execute(script)

    #expect(appState.inputText == "HELLO")
    #expect(coordinator.voiceInsertionPoint == 5)
    #expect(appState.errorMessage == nil)
  }

  @Test func customUndoRestoresLatestInputOnceIncludingPromptExecution() async {
    let (service, appState, textView, coordinator) = makeService(inputText: "first")
    let upper = Script(name: "Upper", scriptPath: "tr a-z A-Z", requiresPrompt: true)
    await service.execute(upper)
    #expect(appState.scriptUndoText == nil)
    await service.execute(upper)
    #expect(appState.scriptUndoText == "first")

    textView.string = "FIRST"
    textView.finalizedString = "FIRST"
    let suffix = Script(name: "Suffix", scriptPath: "sed 's/$/!/'")
    await service.execute(suffix)
    #expect(appState.inputText == "FIRST!")
    #expect(appState.scriptUndoText == "FIRST")

    service.undoLastScript()
    #expect(appState.inputText == "FIRST")
    #expect(textView.replaceTextCalls.last == "FIRST")
    #expect(coordinator.voiceInsertionPoint == 5)
    #expect(appState.scriptUndoText == nil)
    service.undoLastScript()
    #expect(appState.inputText == "FIRST")
  }

  @Test func builtinUndoRestoresFinalizedVolatileText() async {
    let (service, appState, textView, coordinator) = makeService(inputText: "one")
    textView.string = "one two"
    textView.finalizedString = "one"
    textView.volatileRange = NSRange(location: 3, length: 4)
    let script = Script(id: UUID(), builtin: BuiltinScript(feature: .blockQuote)!)

    await service.execute(script)
    #expect(appState.scriptUndoText == "one two")
    service.undoLastScript()
    #expect(appState.inputText == "one two")
    #expect(textView.replaceTextCalls.last == "one two")
    #expect(coordinator.voiceInsertionPoint == 7)
  }

  @Test func failedAndAutoRunScriptsDoNotOfferUndo() async throws {
    let (service, appState, _, _) = makeService(inputText: "original")
    await service.execute(Script(name: "Fail", scriptPath: "exit 1"))
    #expect(appState.scriptUndoText == nil)
    await service.execute(Script(name: "Empty", scriptPath: "printf ''"))
    #expect(appState.scriptUndoText == nil)
    let output = try await service.runAutoScript(
      Script(name: "Auto", scriptPath: "tr a-z A-Z"), on: "original"
    )
    #expect(output == "ORIGINAL")
    #expect(appState.scriptUndoText == nil)
  }

  @Test func executeSkipsWhenAlreadyRunning() async {
    let (service, appState, _, _) = makeService(inputText: "hello")
    beginTestManualScript(in: appState)
    let script = Script(name: "Test", scriptPath: "tr a-z A-Z")

    await service.execute(script)

    #expect(appState.inputText == "hello")
  }

  @Test func executeSkipsWhenNotVisible() async {
    let (service, appState, _, _) = makeService(
      inputText: "hello",
      isInputPanelVisible: false
    )
    let script = Script(name: "Test", scriptPath: "tr a-z A-Z")

    await service.execute(script)

    #expect(appState.inputText == "hello")
  }

  @Test func executeRestoresTextAfterFailure() async {
    let (service, appState, _, _) = makeService(inputText: "original")
    let script = Script(name: "Fail", scriptPath: "exit 1")

    await service.execute(script)

    #expect(appState.inputText == "original")
    #expect(appState.errorMessage?.contains("Fail") == true)
  }

  @Test func executeRestoresTextAfterEmptyOutput() async {
    let (service, appState, _, _) = makeService(inputText: "original")
    let script = Script(name: "Empty", scriptPath: "printf ''")

    await service.execute(script)

    #expect(appState.inputText == "original")
    #expect(appState.errorMessage?.contains("Empty") == true)
  }

  @Test func executeRejectsDifferentScriptWhilePromptIsOpen() async {
    let (service, appState, _, _) = makeService(inputText: "original")
    let promptScript = Script(name: "Prompt", scriptPath: "cat", requiresPrompt: true)
    let otherScript = Script(name: "Other", scriptPath: "tr a-z A-Z")

    await service.execute(promptScript)
    await service.execute(otherScript)

    #expect(appState.inputText == "original")
    #expect(appState.promptScript == promptScript)
  }

  @Test func runAutoScriptPassesEmptySelection() async throws {
    let scriptPath = try makeScript(
      "printf '%s' \"sel=$KOECHO_SELECTION start=$KOECHO_SELECTION_START end=$KOECHO_SELECTION_END\""
    )
    defer { try? FileManager.default.removeItem(atPath: scriptPath) }

    let (service, _, mockTV, _) = makeService(inputText: "hello")
    mockTV.selectedRangeValue = NSRange(location: 3, length: 2)
    let script = Script(name: "Test", scriptPath: scriptPath)

    let result = try await service.runAutoScript(script, on: "hello")

    #expect(result == "sel= start= end=")
  }

  @Test func cycleAutoRunScriptCycles() {
    let (service, appState, _, _) = makeService()
    let script1 = Script(name: "S1", scriptPath: "cat")
    let script2 = Script(name: "S2", scriptPath: "cat")
    appState.settings.script.scripts = [script1, script2]

    service.cycleAutoRunScript()
    #expect(appState.settings.script.autoRunScriptId == script1.id)

    service.cycleAutoRunScript()
    #expect(appState.settings.script.autoRunScriptId == script2.id)

    service.cycleAutoRunScript()
    #expect(appState.settings.script.autoRunScriptId == nil)
  }

  @Test func cycleAutoRunScriptSkipsPromptScripts() {
    let (service, appState, _, _) = makeService()
    let script1 = Script(name: "S1", scriptPath: "cat", requiresPrompt: true)
    let script2 = Script(name: "S2", scriptPath: "cat")
    appState.settings.script.scripts = [script1, script2]

    service.cycleAutoRunScript()
    #expect(appState.settings.script.autoRunScriptId == script2.id)
  }

  @Test func cycleAutoRunScriptClearsSelectionWhenNoScriptsAreEligible() {
    let (service, appState, _, _) = makeService()
    let script = Script(name: "Prompt", scriptPath: "cat", requiresPrompt: true)
    appState.settings.script.scripts = [script]
    appState.settings.script.autoRunScriptId = script.id

    service.cycleAutoRunScript()

    #expect(appState.settings.script.autoRunScriptId == nil)
  }

  @Test func executePassesPanelSelection() async throws {
    let scriptPath = try makeScript(
      "printf '%s' \"sel=$KOECHO_SELECTION start=$KOECHO_SELECTION_START end=$KOECHO_SELECTION_END prompt=$KOECHO_PROMPT\""
    )
    defer { try? FileManager.default.removeItem(atPath: scriptPath) }

    let (service, appState, mockTV, _) = makeService(inputText: "hello world")
    mockTV.string = "hello world"
    mockTV.selectedRangeValue = NSRange(location: 6, length: 5)
    appState.promptText = "my prompt"
    let script = Script(name: "Test", scriptPath: scriptPath)

    await service.execute(script)

    #expect(appState.inputText == "sel=world start=6 end=11 prompt=my prompt")
  }

  @Test(arguments: [
    (NSRange(location: 3, length: 1), "sel=b start=3 end=4"),
    (NSRange(location: 3, length: 2), "sel=bc start=3 end=5"),
  ])
  func executePassesSelectionInUTF16Units(range: NSRange, expected: String) async throws {
    let scriptPath = try makeScript(
      "printf '%s' \"sel=$KOECHO_SELECTION start=$KOECHO_SELECTION_START end=$KOECHO_SELECTION_END\""
    )
    defer { try? FileManager.default.removeItem(atPath: scriptPath) }

    let (service, appState, mockTV, _) = makeService(inputText: "😀abc")
    mockTV.string = "😀abc"
    mockTV.selectedRangeValue = range
    let script = Script(name: "Test", scriptPath: scriptPath)

    await service.execute(script)

    #expect(appState.inputText == expected)
  }

  @Test func executeWithNoSelectionPassesCursorPosition() async throws {
    let scriptPath = try makeScript(
      "printf '%s' \"sel=$KOECHO_SELECTION start=$KOECHO_SELECTION_START end=$KOECHO_SELECTION_END\""
    )
    defer { try? FileManager.default.removeItem(atPath: scriptPath) }

    let (service, appState, mockTV, _) = makeService(inputText: "hello")
    mockTV.string = "hello"
    mockTV.selectedRangeValue = NSRange(location: 3, length: 0)
    let script = Script(name: "Test", scriptPath: scriptPath)

    await service.execute(script)

    #expect(appState.inputText == "sel= start=3 end=3")
  }

  @Test func executeWithNilTextViewPassesZeros() async throws {
    let scriptPath = try makeScript(
      "printf '%s' \"sel=$KOECHO_SELECTION start=$KOECHO_SELECTION_START end=$KOECHO_SELECTION_END\""
    )
    defer { try? FileManager.default.removeItem(atPath: scriptPath) }

    let (service, appState, _, _) = makeService(inputText: "hello")
    service.textView = nil
    let script = Script(name: "Test", scriptPath: scriptPath)

    await service.execute(script)

    #expect(appState.inputText == "sel= start=0 end=0")
  }

  @Test func scriptErrorMessageDescribesRunnerErrors() {
    let (service, _, _, _) = makeService()
    let script = Script(name: "Test", scriptPath: "cat")

    #expect(
      service.scriptErrorMessage(for: ScriptRunnerError.emptyScript, script: script)
        == String(localized: "Script command is empty."))
    #expect(
      service.scriptErrorMessage(for: ScriptRunnerError.timeout, script: script)
        == String(localized: "Script '\(script.name)' timed out."))
    #expect(
      service.scriptErrorMessage(
        for: ScriptRunnerError.nonZeroExit(code: 2, stderr: "failure"), script: script
      )
      .contains("failure"))
    #expect(
      service.scriptErrorMessage(for: ScriptRunnerError.emptyOutput, script: script)
        == String(localized: "Script '\(script.name)' produced empty output."))
  }

  @Test func cancelPromptResetsState() {
    let (service, appState, _, _) = makeService()
    let script = Script(name: "Test", scriptPath: "cat", requiresPrompt: true)
    appState.advanceInputPanel(.showPrompt(script))
    appState.promptText = "some prompt"
    appState.volatilePromptText = "volatile"

    service.cancelPrompt()

    #expect(appState.promptScript == nil)
    #expect(appState.promptText == "")
    #expect(appState.volatilePromptText == "")
  }
}
