import AppKit
import Foundation
import KoechoCore
import KoechoTestSupport
import Testing

@testable import Koecho
@testable import KoechoPlatform

private enum VoiceRecoveryAction: CaseIterable, Sendable {
  case key, cursor, voiceToggle
}

extension InputPanelControllerTests {
  @Test func repeatedSpeechAfterReopeningPanelIsInserted() {
    let ctx = makeController()
    ctx.controller.showPanel()
    ctx.controller.voiceCoordinator.voiceInput(didFinalize: "hello")

    ctx.controller.cancel()
    ctx.controller.showPanel()

    ctx.controller.voiceCoordinator.voiceInput(didFinalize: "hello")
    #expect(ctx.appState.inputText == "hello")
  }

  @Test func onlyFreshSpeechCommitsCompositionAfterCapturingAPreview() async throws {
    let engine = MockRestartableVoiceInputEngine()
    let ctx = makeController(makeEngine: { engine })
    ctx.controller.showPanel()
    let view = try #require(findVoiceInputTextView(in: ctx.controller))
    let coordinator = try #require(ctx.controller.voiceCoordinator)
    view.insertText("前｜後", replacementRange: NSRange(location: 0, length: 0))
    coordinator.moveVoiceInsertionPoint(to: 1, in: view.string)
    engine.delegate?.voiceInput(didUpdateVolatile: "声")
    view.setMarkedText(
      "かな", selectedRange: NSRange(location: 1, length: 0),
      replacementRange: NSRange(location: 2, length: 0))
    try #require(view.hasMarkedText())
    try #require(view.string == "前声かな｜後")
    let previousSession = engine.recognitionSessionID
    engine.delegate?.voiceInput(didUpdateVolatile: "古い途中")
    engine.delegate?.voiceInput(didFinalize: "古い結果")
    #expect(view.hasMarkedText())
    #expect(view.string == "前声かな｜後")

    await coordinator.restartTranscriberTask?.value
    try #require(engine.recognitionSessionID != previousSession)
    engine.delegate?.voiceInput(didUpdateVolatile: "途中")
    #expect(!view.hasMarkedText())
    #expect(view.string == "前声かな途中｜後")
    #expect(ctx.appState.inputText == "前声かな｜後")

    engine.delegate?.voiceInput(didFinalize: "音声")
    engine.delegate?.voiceInput(didFinalize: "結果")
    #expect(view.string == "前声かな音声結果｜後")
    #expect(ctx.appState.inputText == "前声かな音声結果｜後")
  }

  @Test(arguments: [false, true])
  func collectingBodyAfterVoiceStopsKeepsCompositionAndSpeech(confirm: Bool) async throws {
    let engine = MockVoiceInputEngine()
    let ctx = makeController(makeEngine: { engine })
    ctx.controller.showPanel()
    let view = try #require(findVoiceInputTextView(in: ctx.controller))
    view.insertText("前｜後", replacementRange: NSRange(location: 0, length: 0))
    view.setMarkedText(
      "かな", selectedRange: NSRange(location: 2, length: 0),
      replacementRange: NSRange(location: 1, length: 0))
    try #require(view.hasMarkedText())
    engine.delegate?.voiceInput(didFinalize: "音声")
    engine.onStop = { [weak engine] in
      engine?.delegate?.voiceInput(didFinalize: "結果")
    }

    await ctx.controller.toggleVoiceInput()
    #expect(!view.hasMarkedText())
    #expect(view.string == "前かな音声結果｜後")
    #expect(ctx.appState.inputText == "前かな音声結果｜後")

    if confirm {
      let confirmation = try #require(ctx.controller.confirm())
      await confirmation.value
      #expect(ctx.paster.pastedTexts == ["前かな音声結果｜後"])
    } else {
      ctx.controller.cancel()
      #expect(ctx.paster.pastedTexts.isEmpty)
    }
    #expect(!ctx.appState.isInputPanelVisible)
    #expect(ctx.appState.lastContent == "前かな音声結果｜後")

    ctx.controller.showPanel()
    #expect(ctx.appState.inputText.isEmpty)
    #expect(view.string.isEmpty)
  }

  @Test func completedMouseSelectionFinalizesVolatileAndMovesFollowingSpeech() async throws {
    let engine = MockRestartableVoiceInputEngine()
    let ctx = makeController(makeEngine: { engine })
    ctx.controller.showPanel()
    let textView = try #require(findVoiceInputTextView(in: ctx.controller), "textView not found")
    let coordinator = try #require(ctx.controller.voiceCoordinator)
    coordinator.voiceInput(didFinalize: "hello world")
    coordinator.voiceInput(didUpdateVolatile: " again")
    #expect(textView.volatileRange != nil)

    let selection = NSRange(location: 6, length: 0)
    textView.setSelectedRanges(
      [NSValue(range: selection)], affinity: .downstream, stillSelecting: true)
    #expect(textView.volatileRange != nil)
    textView.setSelectedRanges(
      [NSValue(range: selection)], affinity: .downstream, stillSelecting: false)

    #expect(textView.volatileRange == nil)
    #expect(ctx.appState.inputText == "hello world again")
    #expect(textView.selectedRange() == selection)
    #expect(coordinator.voiceInsertionPoint == 6)
    await coordinator.restartTranscriberTask?.value
    #expect(engine.restartTranscriberCallCount == 1)

    coordinator.voiceInput(didUpdateVolatile: "dear ")
    #expect(textView.volatileRange != nil)
    coordinator.voiceInput(didFinalize: "dear ")
    #expect(ctx.appState.inputText == "hello dear world again")
  }

  @Test func completedSelectionKeepsCaretThroughVolatileAutoReplacement() async throws {
    let engine = MockRestartableVoiceInputEngine()
    let ctx = makeController(makeEngine: { engine })
    ctx.appState.settings.replacement.isAutoReplacementEnabled = true
    ctx.controller.showPanel()
    let textView = try #require(findVoiceInputTextView(in: ctx.controller), "textView not found")
    let coordinator = try #require(ctx.controller.voiceCoordinator)
    coordinator.voiceInput(didFinalize: "hello world")
    coordinator.voiceInput(didUpdateVolatile: " again")
    ctx.appState.settings.replacement.addReplacementRule(
      ReplacementRule(pattern: "hello", replacement: "hi")
    )

    textView.setSelectedRanges(
      [NSValue(range: NSRange(location: 6, length: 0))],
      affinity: .downstream,
      stillSelecting: false
    )

    #expect(textView.string == "hi world again")
    #expect(textView.selectedRange() == NSRange(location: 3, length: 0))
    #expect(coordinator.voiceInsertionPoint == 3)
    await coordinator.restartTranscriberTask?.value
    coordinator.voiceInput(didFinalize: "dear ")
    #expect(ctx.appState.inputText == "hi dear world again")
  }

  @Test func cursorMoveKeepsFollowingSpeechThroughFinalization() throws {
    let ctx = makeController()
    ctx.controller.showPanel()
    let textView = try #require(findVoiceInputTextView(in: ctx.controller))
    let coordinator = try #require(ctx.controller.voiceCoordinator)
    coordinator.voiceInput(didFinalize: "今日は晴れです")

    textView.setSelectedRanges(
      [NSValue(range: NSRange(location: 6, length: 0))],
      affinity: .downstream, stillSelecting: false)
    coordinator.voiceInput(didUpdateVolatile: "明日も晴れです")
    #expect(textView.string == "今日は晴れで明日も晴れですす")
    coordinator.voiceInput(didFinalize: "明日も晴れです")

    #expect(textView.volatileRange == nil)
    #expect(ctx.appState.inputText == "今日は晴れで明日も晴れですす")
  }

  @Test func freshFinalAfterLocalFinalizationInsertsText() async throws {
    let ctx = makeController(makeEngine: { MockRestartableVoiceInputEngine() })
    ctx.controller.showPanel()
    let textView = try #require(findVoiceInputTextView(in: ctx.controller), "textView not found")

    ctx.controller.voiceCoordinator.voiceInput(didFinalize: "こんにちは")

    ctx.controller.voiceCoordinator.voiceInput(didUpdateVolatile: "こんにちは")
    textView.finalizeVolatileText()
    textView.onVolatileFinalized?()
    ctx.controller.voiceCoordinator.voiceInput(didFinalize: "stale")
    #expect(!ctx.appState.inputText.contains("stale"))
    ctx.controller.voiceCoordinator.handleTextChanged()
    await ctx.controller.voiceCoordinator.restartTranscriberTask?.value

    ctx.controller.voiceCoordinator.voiceInput(didFinalize: "ありがとう")
    #expect(ctx.appState.inputText.contains("ありがとう"))
  }

  @Test func deletingSpeechDuringEditingDiscardsOldSessionResults() async throws {
    let engine = MockRestartableVoiceInputEngine()
    let ctx = makeController(makeEngine: { engine })
    ctx.appState.settings.script.autoRunScriptId = nil
    ctx.controller.showPanel()
    let textView = try #require(findVoiceInputTextView(in: ctx.controller))
    textView.insertText("before|after", replacementRange: NSRange(location: 0, length: 0))
    await ctx.controller.voiceCoordinator.restartTranscriberTask?.value
    let speechRange = NSRange(location: "before|".utf16.count, length: "draft".utf16.count)
    textView.setSelectedRange(NSRange(location: speechRange.location, length: 0))

    let oldSession = engine.recognitionSessionID
    engine.delegate?.voiceInput(didUpdateVolatile: "draft")
    try #require(textView.string == "before|draftafter")
    textView.insertText("", replacementRange: speechRange)
    try #require(textView.string == "before|after")
    try #require(engine.recognitionSessionID == oldSession)

    engine.delegate?.voiceInput(didFinalize: "draft")
    #expect(textView.string == "before|after")
    engine.delegate?.voiceInputDidAdvancePastPreview()
    engine.delegate?.voiceInput(didFinalize: "next utterance")
    #expect(textView.string == "before|after")

    let restart = try #require(ctx.controller.voiceCoordinator.restartTranscriberTask)
    await restart.value
    try #require(engine.recognitionSessionID != oldSession)
    engine.delegate?.voiceInput(didFinalize: "draft")
    #expect(textView.string == "before|draftafter")

    let confirmation = try #require(ctx.controller.confirm())
    await confirmation.value
    #expect(ctx.paster.pastedTexts == ["before|draftafter"])
  }

  @Test func movingCaretAfterFinalSpeechRestartsRecognition() async throws {
    let engine = MockRestartableVoiceInputEngine()
    let ctx = makeController(makeEngine: { engine })
    ctx.appState.settings.voiceInput.isVoiceInputEnabled = true
    ctx.controller.showPanel()
    let textView = try #require(findVoiceInputTextView(in: ctx.controller))
    let coordinator = try #require(ctx.controller.voiceCoordinator)
    try #require(engine.state == .listening)
    textView.insertText("hello", replacementRange: NSRange(location: 0, length: 0))
    await coordinator.restartTranscriberTask?.value
    engine.delegate?.voiceInput(didFinalize: " world")
    try #require(ctx.appState.inputText == "hello world")
    textView.setSelectedRange(NSRange(location: "hello world".utf16.count, length: 0))
    await coordinator.restartTranscriberTask?.value
    let restartCount = engine.restartTranscriberCallCount
    let previousSession = engine.recognitionSessionID

    textView.setSelectedRange(NSRange(location: 0, length: 0))
    await coordinator.restartTranscriberTask?.value
    #expect(engine.restartTranscriberCallCount == restartCount + 1)
    #expect(engine.recognitionSessionID != previousSession)
    #expect(ctx.appState.inputText == "hello world")

    engine.delegate?.voiceInput(didFinalize: "new ")
    #expect(ctx.appState.inputText == "new hello world")

    textView.setSelectedRanges(
      [NSValue(range: textView.selectedRange())], affinity: .downstream, stillSelecting: false)
    await coordinator.restartTranscriberTask?.value
    #expect(engine.restartTranscriberCallCount == restartCount + 1)
  }

  @Test(arguments: [false, true])
  func extendingSelectionFromSameStartRestartsRecognition(dragging: Bool) async throws {
    let engine = MockRestartableVoiceInputEngine()
    let ctx = makeController(makeEngine: { engine })
    ctx.appState.settings.voiceInput.isVoiceInputEnabled = true
    ctx.controller.showPanel()
    let textView = try #require(findVoiceInputTextView(in: ctx.controller))
    let coordinator = try #require(ctx.controller.voiceCoordinator)
    try #require(engine.state == .listening)
    engine.delegate?.voiceInput(didFinalize: "hello")
    textView.replaceText("hello", selecting: NSRange(location: 0, length: 0))
    let restartCount = engine.restartTranscriberCallCount
    let previousSession = engine.recognitionSessionID
    let selection = NSRange(location: 0, length: 1)

    if dragging {
      textView.setSelectedRanges(
        [NSValue(range: selection)], affinity: .downstream, stillSelecting: true)
      await coordinator.restartTranscriberTask?.value
      #expect(engine.restartTranscriberCallCount == restartCount)
      textView.setSelectedRanges(
        [NSValue(range: selection)], affinity: .downstream, stillSelecting: false)
    } else {
      textView.moveRightAndModifySelection(nil)
    }
    try #require(textView.selectedRange() == selection)
    #expect(ctx.appState.inputText == "hello")

    await coordinator.restartTranscriberTask?.value
    #expect(engine.restartTranscriberCallCount == restartCount + 1)
    #expect(engine.recognitionSessionID != previousSession)
    engine.delegate?.voiceInput(didFinalize: "new ")
    #expect(ctx.appState.inputText == "new hello")

    textView.setSelectedRange(textView.selectedRange())
    await coordinator.restartTranscriberTask?.value
    #expect(engine.restartTranscriberCallCount == restartCount + 1)
  }

  @Test(arguments: VoiceRecoveryAction.allCases)
  fileprivate func editingRecoversFromRestartPreparationFailure(action: VoiceRecoveryAction)
    async throws
  {
    let ctx = makeController(makeEngine: { MockRestartableVoiceInputEngine() })
    ctx.appState.settings.voiceInput.isVoiceInputEnabled = true
    ctx.controller.showPanel()
    let textView = try #require(findVoiceInputTextView(in: ctx.controller))
    let coordinator = try #require(ctx.controller.voiceCoordinator)
    let engine = try #require(coordinator.engine as? MockRestartableVoiceInputEngine)
    try #require(engine.state == .listening)
    engine.delegate?.voiceInput(didFinalize: "before|after")
    textView.setSelectedRange(NSRange(location: 7, length: 0))
    await coordinator.restartTranscriberTask?.value
    #expect(engine.restartTranscriberCallCount == 1)

    engine.delegate?.voiceInput(didUpdateVolatile: "draft")
    try #require(textView.volatileRange != nil)
    let failure = VoiceInputEngineError.recognitionRestartTimedOut
    engine.restartPreparationError = failure
    let capturedSession = engine.recognitionSessionID
    textView.setSelectedRange(NSRange(location: 0, length: 0))
    await coordinator.restartTranscriberTask?.value
    let message = try #require(ctx.appState.errorMessage)
    #expect(ctx.appState.inputText == "before|draftafter")
    #expect(textView.volatileRange == nil)
    engine.delegate?.voiceInput(didFinalize: "stale")
    #expect(ctx.appState.inputText == "before|draftafter")
    textView.setSelectedRange(NSRange(location: 0, length: 0))
    await coordinator.restartTranscriberTask?.value
    #expect(engine.restartTranscriberCallCount == 2)

    switch action {
    case .key, .cursor:
      ctx.appState.errorMessage = nil
      textView.setSelectedRange(NSRange(location: 7, length: 0))
      await coordinator.restartTranscriberTask?.value
      #expect(engine.restartTranscriberCallCount == 3)
      #expect(ctx.appState.errorMessage == message)
      engine.restartPreparationError = nil
      if action == .key {
        textView.insertText("X", replacementRange: textView.selectedRange())
      } else {
        textView.setSelectedRange(NSRange(location: 0, length: 0))
      }
      await coordinator.restartTranscriberTask?.value
      #expect(engine.restartTranscriberCallCount == 4)
      #expect(engine.recognitionSessionID != capturedSession)
      #expect(ctx.appState.errorMessage == nil)
      engine.delegate?.voiceInput(didUpdateVolatile: "new|")
      #expect(textView.volatileRange != nil)
      engine.delegate?.voiceInput(didFinalize: "new|")
      #expect(
        ctx.appState.inputText
          == (action == .key ? "before|Xnew|draftafter" : "new|before|draftafter"))
    case .voiceToggle:
      await ctx.controller.toggleVoiceInput()
      #expect(engine.state == .idle)
      #expect(engine.stopCallCount == 1)
      #expect(engine.delegate == nil)
      textView.insertText("X", replacementRange: textView.selectedRange())
      textView.setSelectedRange(NSRange(location: 0, length: 0))
      await coordinator.restartTranscriberTask?.value
      #expect(engine.restartTranscriberCallCount == 2)
      #expect(ctx.appState.inputText == "Xbefore|draftafter")
      await ctx.controller.toggleVoiceInput()
      let freshEngine = try #require(coordinator.engine as? MockRestartableVoiceInputEngine)
      #expect(freshEngine !== engine)
      #expect(freshEngine.state == .listening)
      #expect(ctx.appState.errorMessage == nil)
      freshEngine.delegate?.voiceInput(didFinalize: "new|")
      #expect(ctx.appState.inputText == "new|Xbefore|draftafter")
    }
  }

  @Test(arguments: [
    VoiceInputEngineError.microphoneAccessDenied,
    .recognitionError(description: "disconnected"),
    .recognitionEnded,
  ])
  func editingRecoversFromAStoppedRecognizer(error: VoiceInputEngineError) async throws {
    let engine = MockRestartableVoiceInputEngine()
    if error == .microphoneAccessDenied { engine.startError = error }
    let ctx = makeController(makeEngine: { engine })
    ctx.controller.showPanel()
    let view = try #require(findVoiceInputTextView(in: ctx.controller))
    let coordinator = try #require(ctx.controller.voiceCoordinator)

    if engine.startError == nil {
      view.insertText("前", replacementRange: view.selectedRange())
      await coordinator.restartTranscriberTask?.value
      engine.emitError(error)
    }
    ctx.appState.settings.replacement.isAutoReplacementEnabled = true
    ctx.appState.settings.replacement.addReplacementRule(
      ReplacementRule(pattern: "補", replacement: "編集"))
    let initialText = ctx.appState.inputText
    let errorMessage = try #require(ctx.appState.errorMessage)
    #expect(engine.state == .error(error))
    let restartsBeforeEdit = engine.restartTranscriberCallCount
    engine.onRestart = { #expect(ctx.appState.errorMessage == errorMessage) }
    engine.restartPreparationError = error

    view.insertText("補", replacementRange: view.selectedRange())
    await coordinator.restartTranscriberTask?.value
    #expect(engine.restartTranscriberCallCount == restartsBeforeEdit + 1)
    #expect(ctx.appState.errorMessage == errorMessage)
    #expect(ctx.appState.inputText == initialText + "編集")

    engine.restartPreparationError = nil
    view.setSelectedRange(NSRange(location: 0, length: 0))
    await coordinator.restartTranscriberTask?.value
    #expect(engine.restartTranscriberCallCount == restartsBeforeEdit + 2)
    #expect(ctx.appState.errorMessage == nil)
    engine.delegate?.voiceInput(didFinalize: "声")
    #expect(ctx.appState.inputText == "声" + initialText + "編集")
    engine.onRestart = nil
  }

  @Test func editingClearsNoPasteTargetErrorWhileVoiceIsListening() async throws {
    let foreground = MockForegroundApplications()
    foreground.frontmostApplication = nil
    let engine = MockVoiceInputEngine()
    let ctx = makeController(foreground: foreground, makeEngine: { engine })
    ctx.appState.settings.voiceInput.isVoiceInputEnabled = true
    ctx.controller.showPanel()
    defer { ctx.controller.cancel() }
    let view = try #require(findVoiceInputTextView(in: ctx.controller))
    await Task.yield()
    try #require(engine.state == .listening)

    #expect(ctx.controller.confirm() == nil)
    #expect(ctx.appState.errorMessage == String(localized: "No paste target application"))

    view.insertText("編", replacementRange: view.selectedRange())
    #expect(ctx.appState.inputText == "編")
    #expect(engine.state == .listening)
    #expect(ctx.appState.errorMessage == nil)
  }

  @Test(arguments: [false, true], [false, true])
  func modelDownloadFailureWaitsForFreshStart(
    failsDuringEdit: Bool, reopenPanel: Bool
  ) async throws {
    var allowsMicrophone = !failsDuringEdit
    var modelRequests = 0
    let foreground = MockForegroundApplications()
    foreground.frontmostApplication = nil
    let ctx = makeController(
      foreground: foreground,
      makeEngine: {
        var dependencies = SpeechAnalyzerEngine.Dependencies()
        dependencies.permissionAction = { allowsMicrophone ? .proceed : .deny }
        dependencies.installationRequest = { _ in
          modelRequests += 1
          return { throw URLError(.notConnectedToInternet) }
        }
        return SpeechAnalyzerEngine(
          locale: Locale(identifier: "ja-JP"), deviceUID: nil,
          verificationCache: SpeechModelVerificationCache(),
          audioInputExclusiveAccess: AudioInputExclusiveAccess(), dependencies: dependencies)
      })
    ctx.appState.settings.voiceInput.isVoiceInputEnabled = true
    ctx.controller.showPanel()
    defer { ctx.controller.cancel() }
    let coordinator = try #require(ctx.controller.voiceCoordinator)
    let engine = try #require(coordinator.engine as? SpeechAnalyzerEngine)
    let view = try #require(findVoiceInputTextView(in: ctx.controller))
    await (try #require(engine.startTask)).value

    if failsDuringEdit {
      #expect(engine.state == .error(.microphoneAccessDenied))
      #expect(modelRequests == 0)
      allowsMicrophone = true
      view.insertText("前", replacementRange: view.selectedRange())
      await coordinator.restartTranscriberTask?.value
    }
    try #require(modelRequests == 1)
    guard case .error(.modelDownloadFailed) = engine.state else {
      Issue.record("Expected a speech model download error")
      return
    }
    let errorMessage = try #require(ctx.appState.errorMessage)
    let initialText = ctx.appState.inputText

    #expect(ctx.controller.confirm() == nil)
    #expect(ctx.appState.errorMessage == String(localized: "No paste target application"))

    view.insertText("編", replacementRange: view.selectedRange())
    await coordinator.restartTranscriberTask?.value
    #expect(ctx.appState.inputText == initialText + "編")
    #expect(modelRequests == 1)
    #expect(ctx.appState.errorMessage == errorMessage)

    view.setSelectedRange(NSRange(location: 0, length: 0))
    await coordinator.restartTranscriberTask?.value
    #expect(modelRequests == 1)
    #expect(ctx.appState.errorMessage == errorMessage)

    view.setSelectedRange(NSRange(location: view.string.utf16.count, length: 0))
    await coordinator.restartTranscriberTask?.value
    view.deleteBackward(nil)
    await coordinator.restartTranscriberTask?.value
    #expect(ctx.appState.inputText == initialText)
    #expect(modelRequests == 1)
    #expect(ctx.appState.errorMessage == errorMessage)

    let shortcut = try #require(ShortcutKey(modifiers: [.control], character: "q"))
    let quote = try #require(BuiltinScript(feature: .blockQuote))
    ctx.appState.settings.script.scripts = [
      Script(id: UUID(), builtin: quote, shortcutKey: shortcut)
    ]
    try #require(ctx.controller.panel.onShortcutKey?(shortcut) == true)
    await ctx.controller.shortcutScriptTask?.value
    await coordinator.restartTranscriberTask?.value
    #expect(ctx.appState.inputText == "> " + initialText)
    #expect(modelRequests == 1)
    #expect(ctx.appState.errorMessage == errorMessage)

    ctx.controller.undoLastScript()
    await coordinator.restartTranscriberTask?.value
    #expect(ctx.appState.inputText == initialText)
    #expect(modelRequests == 1)
    #expect(ctx.appState.errorMessage == errorMessage)

    let promptShortcut = try #require(ShortcutKey(modifiers: [.control], character: "p"))
    let prompt = Script(
      name: "Prompt", scriptPath: "cat", shortcutKey: promptShortcut, requiresPrompt: true)
    ctx.appState.settings.script.scripts.append(prompt)
    try #require(ctx.controller.panel.onShortcutKey?(promptShortcut) == true)
    await ctx.controller.shortcutScriptTask?.value
    let promptEditor = try await promptFieldEditor(in: ctx.controller.panel)
    #expect(ctx.appState.errorMessage == errorMessage)

    promptEditor.insertText("typed", replacementRange: promptEditor.selectedRange())
    let typed = try await waitForCondition(timeout: .seconds(2)) { ctx.appState.promptText == "typed" }
    try #require(typed)
    await coordinator.restartTranscriberTask?.value
    #expect(modelRequests == 1)
    #expect(ctx.appState.errorMessage == errorMessage)
    #expect(ctx.appState.inputText == initialText)
    ctx.controller.cancelPrompt()

    let requestsBeforeFreshStart = modelRequests
    if reopenPanel {
      ctx.controller.cancel()
      ctx.controller.showPanel()
    } else {
      await ctx.controller.toggleVoiceInput()
      #expect(modelRequests == requestsBeforeFreshStart)
      await ctx.controller.toggleVoiceInput()
    }
    let freshEngine = try #require(coordinator.engine as? SpeechAnalyzerEngine)
    await (try #require(freshEngine.startTask)).value
    #expect(modelRequests == requestsBeforeFreshStart + 1)
    #expect(ctx.appState.errorMessage == errorMessage)
  }

  @Test func recoveringCaretMoveUsesEditorSelectionAfterFinalSpeech() async throws {
    let ctx = makeController(makeEngine: { MockRestartableVoiceInputEngine() })
    ctx.appState.settings.voiceInput.isVoiceInputEnabled = true
    ctx.controller.showPanel()
    let textView = try #require(findVoiceInputTextView(in: ctx.controller))
    let coordinator = try #require(ctx.controller.voiceCoordinator)
    let engine = try #require(coordinator.engine as? MockRestartableVoiceInputEngine)
    engine.restartPreparationError = .noAudioInputDevice
    engine.onRestart = { [weak engine, weak textView] in
      textView?.setSelectedRanges(
        [NSValue(range: NSRange(location: 0, length: 0))],
        affinity: .downstream, stillSelecting: true)
      engine?.delegate?.voiceInput(didFinalize: "speech")
    }
    textView.insertText("left|", replacementRange: textView.selectedRange())
    await coordinator.restartTranscriberTask?.value
    #expect(ctx.appState.inputText == "left|speech")
    try #require(ctx.appState.errorMessage != nil)
    let target = coordinator.voiceInsertionPoint
    try #require(textView.selectedRange().location != target)
    engine.onRestart = nil
    engine.restartPreparationError = nil

    let selection = NSValue(range: NSRange(location: target, length: 0))
    textView.setSelectedRanges([selection], affinity: .downstream, stillSelecting: true)
    #expect(engine.state == .restartPreparationFailed(.noAudioInputDevice))
    textView.setSelectedRanges([selection], affinity: .downstream, stillSelecting: false)
    await coordinator.restartTranscriberTask?.value

    #expect(engine.state == .listening)
    #expect(ctx.appState.errorMessage == nil)
    if engine.state == .listening {
      engine.delegate?.voiceInput(didFinalize: "|new")
    }
    #expect(ctx.appState.inputText == "left|speech|new")
  }

  @Test(arguments: [false, true])
  func togglingVoiceDuringRecoveryPreservesOnlyUnrelatedErrors(showUnrelatedError: Bool) async throws {
    let ctx = makeController(makeEngine: { MockRestartableVoiceInputEngine() })
    ctx.appState.settings.voiceInput.isVoiceInputEnabled = true
    ctx.controller.showPanel()
    let textView = try #require(findVoiceInputTextView(in: ctx.controller))
    let coordinator = try #require(ctx.controller.voiceCoordinator)
    let engine = try #require(coordinator.engine as? MockRestartableVoiceInputEngine)
    engine.delegate?.voiceInput(didFinalize: "before|after")
    textView.setSelectedRange(NSRange(location: 7, length: 0))
    engine.delegate?.voiceInput(didUpdateVolatile: "draft")
    engine.restartPreparationError = .noAudioInputDevice
    textView.setSelectedRange(NSRange(location: 0, length: 0))
    await coordinator.restartTranscriberTask?.value
    let voiceError = try #require(ctx.appState.errorMessage)
    #expect(ctx.appState.inputText == "before|draftafter")
    #expect(textView.volatileRange == nil)

    let unrelatedError = showUnrelatedError ? "Unrelated input error" : nil
    if let unrelatedError { ctx.appState.errorMessage = unrelatedError }
    let preparationStarted = AsyncStream<Void>.makeStream()
    var resumePreparation: CheckedContinuation<Void, Never>?
    engine.onRestart = {
      await withCheckedContinuation { continuation in
        resumePreparation = continuation
        preparationStarted.continuation.yield(())
      }
    }
    engine.restartPreparationError = nil
    let originalSession = engine.recognitionSessionID
    textView.setSelectedRange(NSRange(location: 7, length: 0))
    let retry = try #require(coordinator.restartTranscriberTask)
    for await _ in preparationStarted.stream { break }
    defer { resumePreparation?.resume() }
    #expect(engine.state == .listening)
    #expect(ctx.appState.errorMessage == (unrelatedError ?? voiceError))
    #expect(engine.recognitionSessionID == originalSession)

    await ctx.controller.toggleVoiceInput()
    #expect(engine.state == .idle)
    #expect(engine.delegate == nil)
    #expect(ctx.appState.errorMessage == unrelatedError)
    await ctx.controller.toggleVoiceInput()
    let freshEngine = try #require(coordinator.engine as? MockRestartableVoiceInputEngine)
    #expect(freshEngine !== engine)
    #expect(freshEngine.state == .listening)
    #expect(ctx.appState.inputText == "before|draftafter")
    #expect(textView.selectedRange().location == 7)

    resumePreparation?.resume()
    resumePreparation = nil
    await retry.value
    #expect(engine.state == .idle)
    #expect(engine.recognitionSessionID == originalSession)
    freshEngine.delegate?.voiceInput(didFinalize: "new|")
    #expect(ctx.appState.inputText == "before|new|draftafter")
    #expect(ctx.appState.errorMessage == unrelatedError)
  }
}

extension InputPanelControllerTests {
  @Test(arguments: [true, false])
  func promptEditRetriesStoppedVoiceInput(recovers: Bool) async throws {
    let engine = MockRestartableVoiceInputEngine()
    engine.startError = .microphoneAccessDenied
    engine.restartPreparationError = recovers ? nil : .microphoneAccessDenied
    let ctx = makeController(makeEngine: { engine })
    let shortcut = try #require(ShortcutKey(modifiers: [.control], character: "p"))
    let prompt = Script(
      name: "Prompt", scriptPath: "cat", shortcutKey: shortcut, requiresPrompt: true)
    ctx.appState.settings.script.scripts = [prompt]
    ctx.controller.showPanel()
    await Task.yield()
    let errorMessage = try #require(ctx.appState.errorMessage)

    try #require(ctx.controller.panel.onShortcutKey?(shortcut) == true)
    await ctx.controller.shortcutScriptTask?.value
    let fieldEditor = try await promptFieldEditor(in: ctx.controller.panel)
    #expect(ctx.appState.errorMessage == errorMessage)
    #expect(engine.restartTranscriberCallCount == 0)

    engine.onRestart = { #expect(ctx.appState.errorMessage == errorMessage) }
    defer { engine.onRestart = nil }
    fieldEditor.insertText("typed", replacementRange: fieldEditor.selectedRange())
    let typed = try await waitForCondition(timeout: .seconds(2)) { ctx.appState.promptText == "typed" }
    try #require(typed)
    await ctx.controller.voiceCoordinator.restartTranscriberTask?.value
    #expect(engine.restartTranscriberCallCount == 1)
    #expect(ctx.appState.errorMessage == (recovers ? nil : errorMessage))
    if recovers {
      #expect(engine.state == .listening)
      engine.delegate?.voiceInput(didFinalize: " spoken")
      #expect(ctx.appState.promptText == "typed spoken")
    }
    #expect(ctx.appState.inputText.isEmpty)
  }

  @Test func promptEditKeepsShownSpeechOnce() async throws {
    let engine = MockRestartableVoiceInputEngine()
    let ctx = makeController(makeEngine: { engine })
    let shortcut = try #require(ShortcutKey(modifiers: [.control], character: "p"))
    ctx.appState.settings.script.scripts = [
      Script(name: "Prompt", scriptPath: "cat", shortcutKey: shortcut, requiresPrompt: true)
    ]
    ctx.controller.showPanel()
    await Task.yield()
    try #require(ctx.controller.panel.onShortcutKey?(shortcut) == true)
    await ctx.controller.shortcutScriptTask?.value
    let fieldEditor = try await promptFieldEditor(in: ctx.controller.panel)
    engine.delegate?.voiceInput(didUpdateVolatile: "spoken")
    let shown = try await waitForCondition(timeout: .seconds(2)) { fieldEditor.string == "spoken" }
    try #require(shown)

    fieldEditor.insertText("!", replacementRange: NSRange(location: 6, length: 0))
    let edited = try await waitForCondition(timeout: .seconds(2)) { ctx.appState.promptText == "spoken!" }
    try #require(edited)
    engine.delegate?.voiceInput(didFinalize: "spoken")
    #expect(ctx.appState.promptText == "spoken!")

    await ctx.controller.voiceCoordinator.restartTranscriberTask?.value
    #expect(engine.restartTranscriberCallCount == 1)
    engine.delegate?.voiceInput(didFinalize: " next")
    #expect(ctx.appState.promptText == "spoken! next")
  }

  @Test(arguments: [false, true])
  func manualScriptReceivesPromptTextBeingComposed(showsSpeech: Bool) async throws {
    let engine = MockRestartableVoiceInputEngine()
    let ctx = makeController(makeEngine: { engine })
    let shortcut = try #require(ShortcutKey(modifiers: [.control], character: "p"))
    ctx.appState.settings.script.scripts = [
      Script(
        name: "Prompt", scriptPath: "printf '%s' \"$KOECHO_PROMPT\"", shortcutKey: shortcut,
        requiresPrompt: true)
    ]
    ctx.controller.showPanel()
    await Task.yield()
    try #require(ctx.controller.panel.onShortcutKey?(shortcut) == true)
    await ctx.controller.shortcutScriptTask?.value
    let fieldEditor = try await promptFieldEditor(in: ctx.controller.panel)
    if showsSpeech {
      engine.delegate?.voiceInput(didUpdateVolatile: "短く")
    } else {
      fieldEditor.insertText("短く", replacementRange: fieldEditor.selectedRange())
    }
    try #require(
      try await waitForCondition(timeout: .seconds(2)) {
        fieldEditor.string == "短く"
          && ctx.appState.promptText + ctx.appState.volatilePromptText == "短く"
      })
    fieldEditor.setMarkedText(
      "して", selectedRange: NSRange(location: 2, length: 0),
      replacementRange: NSRange(location: fieldEditor.string.utf16.count, length: 0))
    try #require(fieldEditor.hasMarkedText())

    try #require(ctx.controller.panel.onShortcutKey?(shortcut) == true)
    await ctx.controller.shortcutScriptTask?.value

    #expect(ctx.appState.inputText == "短くして")
    #expect(ctx.appState.promptScript == nil)
  }

  private func promptFieldEditor(in panel: InputPanel) async throws -> NSTextView {
    let focused = try await waitForCondition(timeout: .seconds(2)) {
      panel.contentView?.layoutSubtreeIfNeeded()
      return (panel.firstResponder as? NSTextView)?.isFieldEditor == true
    }
    try #require(focused)
    return try #require(panel.firstResponder as? NSTextView)
  }
}
