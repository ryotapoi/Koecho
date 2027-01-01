import AppKit
import Foundation
import KoechoCore
import KoechoTestSupport
import SwiftUI
import Testing

@testable import Koecho
@testable import KoechoPlatform

extension InputPanelControllerTests {
  enum SpeechBeforeEmptyFinal: CaseIterable {
    case untouched, incorporated, edited, deleted, noFinal
  }

  @Test(arguments: [false, true], SpeechBeforeEmptyFinal.allCases)
  func confirmRespectsSpeechPreviewOnEmptyFinal(autoRun: Bool, speech: SpeechBeforeEmptyFinal) async throws {
    let engine = MockVoiceInputEngine()
    let ctx = makeController(makeEngine: { engine })
    let script = Script(name: "Prefix", scriptPath: "printf 'processed: '; cat")
    ctx.appState.settings.script.scripts = [script]
    ctx.appState.settings.script.autoRunScriptId = autoRun ? script.id : nil
    ctx.controller.showPanel()
    await Task.yield()
    let view = try #require(findVoiceInputTextView(in: ctx.controller))
    view.insertText("before|after", replacementRange: NSRange(location: 0, length: 0))
    let speechRange = NSRange(location: "before|".utf16.count, length: "draft".utf16.count)
    view.setSelectedRange(NSRange(location: speechRange.location, length: 0))
    engine.delegate?.voiceInput(didUpdateVolatile: "draft")
    try #require(view.string == "before|draftafter")

    switch speech {
    case .untouched, .noFinal:
      break
    case .incorporated:
      let caret = NSRange(location: NSMaxRange(speechRange), length: 0)
      view.setSelectedRanges([NSValue(range: caret)], affinity: .downstream, stillSelecting: false)
    case .edited:
      view.insertText("edited", replacementRange: speechRange)
    case .deleted:
      view.insertText("", replacementRange: speechRange)
    }

    if speech != .noFinal {
      engine.onStop = { [weak engine] in
        engine?.delegate?.voiceInput(didFinalize: "")
      }
    }
    let confirmation = try #require(ctx.controller.confirm())
    await confirmation.value

    let expected = switch speech {
    case .untouched, .deleted: "before|after"
    case .incorporated, .noFinal: "before|draftafter"
    case .edited: "before|editedafter"
    }
    #expect(ctx.paster.pastedTexts == [autoRun ? "processed: \(expected)" : expected])
  }

  @Test(arguments: [false, true])
  func confirmWithOnlyRetractedSpeechDoesNotPaste(autoRun: Bool) async throws {
    let engine = MockVoiceInputEngine()
    let ctx = makeController(makeEngine: { engine })
    let script = Script(name: "Prefix", scriptPath: "printf 'processed: '; cat")
    ctx.appState.settings.script.scripts = [script]
    ctx.appState.settings.script.autoRunScriptId = autoRun ? script.id : nil
    ctx.controller.showPanel()
    await Task.yield()
    let view = try #require(findVoiceInputTextView(in: ctx.controller))
    engine.delegate?.voiceInput(didUpdateVolatile: "draft")
    try #require(view.string == "draft")
    engine.onStop = { [weak engine] in
      engine?.delegate?.voiceInput(didFinalize: "")
    }
    let confirmation = try #require(ctx.controller.confirm())
    await confirmation.value

    #expect(ctx.paster.pastedTexts.isEmpty)
    #expect(ctx.historyStore.entries.isEmpty)
    #expect(!ctx.appState.isInputPanelVisible)
  }

  @Test func confirmWithoutAutoRunKeepsDeletedSpeechOutOfPaste() async throws {
    let engine = MockVoiceInputEngine()
    let ctx = makeController(makeEngine: { engine })
    ctx.appState.settings.script.autoRunScriptId = nil
    ctx.controller.showPanel()
    await Task.yield()
    let view = try #require(findVoiceInputTextView(in: ctx.controller))
    view.insertText("before|after", replacementRange: NSRange(location: 0, length: 0))
    let speechPosition = NSRange(location: "before|".utf16.count, length: 0)
    view.setSelectedRange(speechPosition)

    engine.delegate?.voiceInput(didUpdateVolatile: "whole")
    try #require(view.string == "before|wholeafter")
    let speechRange = NSRange(location: speechPosition.location, length: "whole".utf16.count)
    view.setSelectedRanges([NSValue(range: speechRange)], affinity: .downstream, stillSelecting: false)
    view.insertText("", replacementRange: speechRange)
    try #require(view.string == "before|after")

    engine.onStop = { [weak engine] in
      engine?.delegate?.voiceInput(didFinalize: "whole phrase")
      engine?.delegate?.voiceInputDidAdvancePastPreview()
      engine?.delegate?.voiceInput(didFinalize: " next utterance")
    }
    let confirmation = try #require(ctx.controller.confirm())
    await confirmation.value

    #expect(ctx.paster.pastedTexts == ["before|after"])
  }

  @Test func confirmWithoutAutoRunKeepsFinalAndVolatileSpeechInPlace() async throws {
    let original = "original clipboard"
    let clipboard = ClipboardPasteTestSupport(original: original)
    let initialChangeCount = clipboard.pasteboard.changeCount
    let foreground = clipboard.foreground
    let engine = MockVoiceInputEngine()
    let ctx = makeController(paster: clipboard.paster, foreground: foreground, makeEngine: { engine })
    ctx.appState.settings.script.autoRunScriptId = nil
    ctx.appState.settings.paste.pasteDelay = 0.1
    ctx.controller.showPanel()
    await Task.yield()
    let view = try #require(findVoiceInputTextView(in: ctx.controller))
    view.insertText("before|after", replacementRange: NSRange(location: 0, length: 0))
    let speechPosition = NSRange(location: "before|".utf16.count, length: 0)
    view.setSelectedRange(speechPosition)
    engine.emitVolatile("first")
    try #require(view.string == "before|firstafter")

    let stopStarted = AsyncStream<Void>.makeStream()
    let finishStop = AsyncStream<Void>.makeStream()
    engine.onStop = {
      stopStarted.continuation.yield(())
      for await _ in finishStop.stream { break }
    }
    defer { finishStop.continuation.finish() }

    let confirmation = try #require(ctx.controller.confirm())
    let completion = Task {
      await confirmation.value
      stopStarted.continuation.finish()
    }
    var stop = stopStarted.stream.makeAsyncIterator()
    try #require(await stop.next() != nil)
    foreground.activate(foreground.applicationB)
    #expect(ctx.appState.isInputPanelVisible)
    #expect(clipboard.deliveries.isEmpty)
    #expect(clipboard.pasteboard.text == original)
    #expect(clipboard.pasteboard.changeCount == initialChangeCount)

    engine.emitFinal("first phrase")
    engine.emitVolatile(" next")
    finishStop.continuation.yield(())
    await completion.value

    let expected = "before|first phrase nextafter"
    let restored = try await waitForCondition(timeout: .seconds(2)) { clipboard.pasteboard.text == original }

    #expect(clipboard.deliveries == [
      .init(applicationPID: foreground.applicationA.processIdentifier, text: expected)
    ])
    #expect(restored)
    #expect(!ctx.appState.isInputPanelVisible)
    #expect(!ctx.controller.panel.isVisible)
    #expect(ctx.historyStore.entries.map(\.text) == [expected])
  }

  @Test(arguments: [true, false])
  func confirmWithoutAutoRunUsesBodySpeechAfterClosingPrompt(previewInBody: Bool) async throws {
    let engine = MockVoiceInputEngine()
    let ctx = makeController(makeEngine: { engine })
    let shortcut = ShortcutKey(modifiers: [.control], character: "p")!
    let script = Script(name: "Prompt", scriptPath: "cat", shortcutKey: shortcut, requiresPrompt: true)
    ctx.appState.settings.script.scripts = [script]
    ctx.appState.settings.script.autoRunScriptId = nil
    ctx.controller.showPanel()
    await Task.yield()
    let view = try #require(findVoiceInputTextView(in: ctx.controller))
    view.insertText("before|after", replacementRange: NSRange(location: 0, length: 0))

    try #require(ctx.controller.panel.onShortcutKey?(shortcut) == true)
    await ctx.controller.shortcutScriptTask?.value
    try #require(ctx.appState.promptScript == script)
    ctx.controller.voiceCoordinator.currentVoiceTarget = .prompt
    engine.delegate?.voiceInput(didUpdateVolatile: "wh")
    try #require(ctx.appState.volatilePromptText == "wh")

    ctx.controller.panel.onEscape?()
    try #require(ctx.appState.promptScript == nil)
    try #require(ctx.appState.volatilePromptText.isEmpty)
    view.setSelectedRange(NSRange(location: "before|".utf16.count, length: 0))
    if previewInBody {
      engine.delegate?.voiceInputDidAdvancePastPreview()
      engine.delegate?.voiceInput(didUpdateVolatile: "whole")
      try #require(view.string == "before|wholeafter")
    }

    engine.onStop = { [weak engine] in
      engine?.delegate?.voiceInput(didFinalize: "whole phrase")
    }
    let confirmation = try #require(ctx.controller.confirm())
    await confirmation.value

    #expect(ctx.paster.pastedTexts == [previewInBody ? "before|whole phraseafter" : "before|after"])
  }

  @Test(arguments: [true, false], [true, false])
  func closedPromptSpeechStaysOutOfBodyAndReopenedPrompt(
    closeWithEscape: Bool, reopenBeforeFinal: Bool
  ) async throws {
    let engine = MockVoiceInputEngine()
    let ctx = makeController(makeEngine: { engine })
    let shortcut = ShortcutKey(modifiers: [.control], character: "p")!
    let script = Script(
      name: "Prompt", scriptPath: "cat", shortcutKey: shortcut, requiresPrompt: true)
    ctx.appState.settings.script.scripts = [script]
    ctx.controller.showPanel()
    await Task.yield()
    let view = try #require(findVoiceInputTextView(in: ctx.controller))
    view.insertText("before|after", replacementRange: NSRange(location: 0, length: 0))
    view.setSelectedRange(NSRange(location: "before|".utf16.count, length: 0))

    try #require(ctx.controller.panel.onShortcutKey?(shortcut) == true)
    await ctx.controller.shortcutScriptTask?.value
    try #require(ctx.appState.promptScript == script)
    ctx.controller.voiceCoordinator.currentVoiceTarget = .prompt
    engine.delegate?.voiceInput(didUpdateVolatile: "old")
    try #require(ctx.appState.volatilePromptText == "old")
    if closeWithEscape {
      ctx.controller.panel.onEscape?()
    } else {
      ctx.controller.cancelPrompt()
    }
    try #require(ctx.appState.promptScript == nil)

    engine.delegate?.voiceInput(didUpdateVolatile: "old prompt")
    #expect(view.string == "before|after")
    #expect(view.volatileRange == nil)
    func reopenPrompt() async throws {
      try #require(ctx.controller.panel.onShortcutKey?(shortcut) == true)
      await ctx.controller.shortcutScriptTask?.value
      try #require(ctx.appState.promptScript == script)
      ctx.controller.voiceCoordinator.currentVoiceTarget = .prompt
    }
    if reopenBeforeFinal { try await reopenPrompt() }
    engine.delegate?.voiceInput(didFinalize: "old prompt result")
    #expect(ctx.appState.promptText.isEmpty)
    #expect(ctx.appState.volatilePromptText.isEmpty)
    #expect(view.finalizedString == "before|after")

    if !reopenBeforeFinal { try await reopenPrompt() }
    engine.delegate?.voiceInput(didUpdateVolatile: "new")
    engine.delegate?.voiceInput(didFinalize: "new prompt result")
    #expect(ctx.appState.promptText == "new prompt result")
    #expect(ctx.appState.volatilePromptText.isEmpty)
  }

  @Test func bodySpeechFinishesInPlaceAfterOpeningPrompt() async throws {
    let engine = MockVoiceInputEngine()
    let ctx = makeController(makeEngine: { engine })
    let shortcut = ShortcutKey(modifiers: [.control], character: "p")!
    let script = Script(
      name: "Prompt", scriptPath: "cat", shortcutKey: shortcut, requiresPrompt: true)
    ctx.appState.settings.script.scripts = [script]
    ctx.controller.showPanel()
    await Task.yield()
    let view = try #require(findVoiceInputTextView(in: ctx.controller))
    view.insertText("before|after", replacementRange: NSRange(location: 0, length: 0))
    view.setSelectedRange(NSRange(location: "before|".utf16.count, length: 0))
    engine.delegate?.voiceInput(didUpdateVolatile: "bo")
    try #require(view.string == "before|boafter")
    try #require(view.volatileRange != nil)

    try #require(ctx.controller.panel.onShortcutKey?(shortcut) == true)
    await ctx.controller.shortcutScriptTask?.value
    try #require(ctx.appState.promptScript == script)
    ctx.controller.voiceCoordinator.currentVoiceTarget = .prompt
    engine.delegate?.voiceInput(didUpdateVolatile: "body")
    #expect(view.string == "before|bodyafter")
    #expect(ctx.appState.volatilePromptText.isEmpty)
    engine.delegate?.voiceInput(didFinalize: "body result")
    #expect(view.finalizedString == "before|body resultafter")
    #expect(view.volatileRange == nil)
    #expect(ctx.appState.promptText.isEmpty)
    #expect(ctx.appState.volatilePromptText.isEmpty)

    engine.delegate?.voiceInput(didUpdateVolatile: "pr")
    engine.delegate?.voiceInput(didFinalize: "prompt")
    #expect(ctx.appState.promptText == "prompt")
  }

  @Test(arguments: [true, false])
  func closingPromptReplacesRunningRestart(closeWithEscape: Bool) async throws {
    let (ctx, engine, view, shortcut) = try await makePromptRestartContext()
    let started = AsyncStream<Void>.makeStream()
    let resume = AsyncStream<Void>.makeStream()
    defer { resume.continuation.finish() }
    let waitForRelease = Task { for await _ in resume.stream { break } }
    engine.onRestart = { [weak engine] in
      guard engine?.restartTranscriberCallCount == 1 else { return }
      started.continuation.yield(())
      await waitForRelease.value
    }
    ctx.controller.voiceCoordinator.handleTextChanged()
    let oldRestart = try #require(ctx.controller.voiceCoordinator.restartTranscriberTask)
    for await _ in started.stream { break }
    let oldSession = engine.recognitionSessionID

    try await openPrompt(in: ctx, shortcut: shortcut)
    engine.delegate?.voiceInput(didUpdateVolatile: "old prompt")
    if closeWithEscape { ctx.controller.panel.onEscape?() }
    else { ctx.controller.cancelPrompt() }
    try #require(ctx.appState.promptScript == nil)
    let replacement = try #require(ctx.controller.voiceCoordinator.restartTranscriberTask)
    #expect(oldRestart.isCancelled)

    engine.delegate?.voiceInputDidAdvancePastPreview()
    engine.delegate?.voiceInput(didFinalize: "old body")
    #expect(view.string == "before|after")
    try await openPrompt(in: ctx, shortcut: shortcut)
    engine.delegate?.voiceInput(didUpdateVolatile: "old preview")
    engine.delegate?.voiceInput(didFinalize: "old final")
    #expect(ctx.appState.volatilePromptText.isEmpty)
    #expect(ctx.appState.promptText.isEmpty)
    #expect(view.finalizedString == "before|after")

    resume.continuation.finish()
    await replacement.value
    #expect(engine.restartTranscriberCallCount == 2)
    #expect(engine.recognitionSessionID != oldSession)
    engine.delegate?.voiceInput(didUpdateVolatile: "fresh")
    #expect(ctx.appState.volatilePromptText == "fresh")
  }

  @Test(arguments: [true, false])
  func immediateConfirmAfterClosingPromptDropsOldSession(keepBodyPreview: Bool) async throws {
    let (ctx, engine, view, shortcut) = try await makePromptRestartContext()
    if keepBodyPreview {
      engine.delegate?.voiceInput(didUpdateVolatile: "body draft")
      try #require(view.volatileRange != nil)
    }
    try await openPrompt(in: ctx, shortcut: shortcut)
    if !keepBodyPreview {
      engine.delegate?.voiceInput(didUpdateVolatile: "old prompt")
      try #require(ctx.appState.volatilePromptText == "old prompt")
    }

    ctx.controller.cancelPrompt()
    engine.onStop = { [weak engine] in
      engine?.delegate?.voiceInput(didFinalize: "old final")
      engine?.delegate?.voiceInputDidAdvancePastPreview()
      engine?.delegate?.voiceInput(didFinalize: "old next section")
    }
    let confirmation = try #require(ctx.controller.confirm())
    await confirmation.value

    #expect(engine.stopCallCount == 1)
    #expect(engine.restartTranscriberCallCount == 0)
    let expected = keepBodyPreview ? "before|body draftafter" : "before|after"
    #expect(ctx.paster.pastedTexts == [expected])
  }

  @Test(arguments: [true, false])
  func closingPromptRestartsVoiceOnlyWhenActive(voiceOn: Bool) async throws {
    let (ctx, engine, view, shortcut) = try await makePromptRestartContext(voiceOn: voiceOn)
    let originalSession = engine.recognitionSessionID
    try await openPrompt(in: ctx, shortcut: shortcut)
    if voiceOn {
      engine.delegate?.voiceInput(didFinalize: "previous prompt")
      try #require(ctx.appState.promptText == "previous prompt")
    }

    ctx.controller.panel.onEscape?()
    await ctx.controller.voiceCoordinator.restartTranscriberTask?.value

    #expect(ctx.appState.promptScript == nil)
    #expect(view.selectedRange() == NSRange(location: "before|".utf16.count, length: 0))
    #expect(engine.restartTranscriberCallCount == (voiceOn ? 1 : 0))
    if voiceOn {
      #expect(engine.recognitionSessionID != originalSession)
      engine.delegate?.voiceInput(didUpdateVolatile: "new")
      #expect(view.string == "before|newafter")
      engine.delegate?.voiceInput(didFinalize: "new body")
      #expect(view.finalizedString == "before|new bodyafter")
      #expect(view.volatileRange == nil)
    } else {
      #expect(engine.state == .idle)
      #expect(view.string == "before|after")
    }
  }

  @Test(arguments: [true, false], ["whole phrase", ""])
  func closingPromptDuringRecognitionStopPreservesBodyFinal(
    changesLanguage: Bool, final: String
  ) async throws {
    let (ctx, engine, view, shortcut) = try await makePromptRestartContext()
    ctx.appState.settings.voiceInput.speechAnalyzerLocale = "ja-JP"
    engine.delegate?.voiceInput(didUpdateVolatile: "draft")
    try #require(view.string == "before|draftafter")
    try await openPrompt(in: ctx, shortcut: shortcut)

    let finish = AsyncStream<Void>.makeStream()
    defer { finish.continuation.finish() }
    engine.onStop = {
      for await _ in finish.stream { break }
    }
    let stopping = Task.immediate { @MainActor in
      if changesLanguage {
        await ctx.controller.selectLanguage("en-US")
      } else {
        await ctx.controller.toggleVoiceInput()
      }
    }
    try #require(engine.state == .stopping)
    if changesLanguage {
      ctx.controller.cancelPrompt()
    } else {
      ctx.controller.panel.onEscape?()
    }
    try #require(ctx.appState.promptScript == nil)

    engine.delegate?.voiceInput(didFinalize: final)
    finish.continuation.finish()
    await stopping.value

    #expect(view.finalizedString == "before|\(final)after")
    #expect(ctx.appState.inputText == "before|\(final)after")
    #expect(view.volatileRange == nil)
    #expect(engine.stopCallCount == 1)
    #expect(engine.restartTranscriberCallCount == 0)
  }

  private func makePromptRestartContext(voiceOn: Bool = true) async throws
    -> (TestContext, MockRestartableVoiceInputEngine, VoiceInputTextView, ShortcutKey)
  {
    let engine = MockRestartableVoiceInputEngine()
    let ctx = makeController(makeEngine: { engine })
    let shortcut = ShortcutKey(modifiers: [.control], character: "p")!
    ctx.appState.settings.script.scripts = [
      Script(name: "Prompt", scriptPath: "cat", shortcutKey: shortcut, requiresPrompt: true)
    ]
    ctx.appState.settings.script.autoRunScriptId = nil
    ctx.appState.settings.voiceInput.isVoiceInputEnabled = voiceOn
    ctx.controller.showPanel()
    await Task.yield()
    let view = try #require(findVoiceInputTextView(in: ctx.controller))
    let body = "before|after"
    let position = "before|".utf16.count
    view.replaceText(body, selecting: NSRange(location: position, length: 0), applying: nil)
    ctx.appState.setInputText(body)
    ctx.controller.voiceCoordinator.moveVoiceInsertionPoint(to: position, in: body)
    return (ctx, engine, view, shortcut)
  }

  private func openPrompt(in ctx: TestContext, shortcut: ShortcutKey) async throws {
    try #require(ctx.controller.panel.onShortcutKey?(shortcut) == true)
    await ctx.controller.shortcutScriptTask?.value
    try #require(ctx.appState.promptScript != nil)
    ctx.controller.voiceCoordinator.currentVoiceTarget = .prompt
  }

  @Test func confirmUsesCurrentApplicationAndReadsSelectionFromOpeningApplication() async {
    let reader = MockSelectedTextReader()
    reader.resultToReturn = SelectedTextResult(text: "opening selection")
    let ctx = makeController(selectedTextReader: reader)
    ctx.appState.settings.voiceInput.isVoiceInputEnabled = false
    ctx.controller.showPanel()
    ctx.foreground.activate(ctx.foreground.applicationB)

    await ctx.controller.confirm()?.value

    #expect(reader.readPIDs == [ctx.foreground.applicationA.processIdentifier])
    #expect(ctx.paster.pastedTexts == ["opening selection"])
    #expect(ctx.paster.pastedApplications.map(\.processIdentifier) == [
      ctx.foreground.applicationB.processIdentifier
    ])
    #expect(ctx.historyStore.entries.map(\.text) == ["opening selection"])
  }

  @Test func confirmUsesLatestExternalActivationWhenKoechoIsFrontmost() async {
    let ctx = makeController()
    ctx.appState.settings.voiceInput.isVoiceInputEnabled = false
    ctx.foreground.activate(.current)
    ctx.controller.showPanel()
    ctx.foreground.activate(ctx.foreground.applicationA)
    ctx.foreground.activate(ctx.foreground.applicationB)
    ctx.foreground.activate(.current)
    ctx.controller.showPanel()
    ctx.appState.setInputText("hello")

    await ctx.controller.confirm()?.value

    #expect(ctx.paster.pastedTexts == ["hello"])
    #expect(ctx.paster.pastedApplications.first === ctx.foreground.applicationB)
  }

  @Test func unpinnedConfirmSamplesFrontmostApplicationBeforeActivationNotification() async {
    let ctx = makeController()
    ctx.appState.settings.voiceInput.isVoiceInputEnabled = false
    ctx.controller.showPanel()
    ctx.appState.setInputText("hello")
    #expect(ctx.foreground.monitor.displayedPasteTarget === ctx.foreground.applicationA)
    ctx.foreground.frontmostApplication = ctx.foreground.applicationB

    await ctx.controller.confirm()?.value

    #expect(ctx.paster.pastedTexts == ["hello"])
    #expect(ctx.paster.pastedApplications.first === ctx.foreground.applicationB)
  }

  enum UnpinnedConfirmationOutcome: CaseIterable {
    case pasted, scriptFailed, pasteFailed
  }

  @Test(arguments: UnpinnedConfirmationOutcome.allCases)
  func unpinnedConfirmationDisplaysTheAcceptedTargetUntilCompletion(
    outcome: UnpinnedConfirmationOutcome
  ) async throws {
    let engine = MockVoiceInputEngine()
    let ctx = makeController(makeEngine: { engine })
    let foreground = ctx.foreground
    let script = Script(
      name: "Prefix", scriptPath: outcome == .scriptFailed ? "exit 7" : "printf 'processed: '; cat")
    ctx.appState.settings.script.scripts = [script]
    ctx.appState.settings.script.autoRunScriptId = script.id
    ctx.controller.showPanel()
    await Task.yield()
    let hostingView = try #require(
      ctx.controller.panel.contentView as? NSHostingView<InputPanelContent>)
    let content = hostingView.rootView

    foreground.activate(foreground.applicationB)
    #expect(content.displayedPasteTarget === foreground.applicationB)
    foreground.activate(foreground.applicationA)
    try #require(content.displayedPasteTarget === foreground.applicationA)
    try #require(!foreground.monitor.isPasteTargetPinned)
    let textView = try #require(findVoiceInputTextView(in: ctx.controller))
    textView.replaceText("hello")
    engine.onStop = {
      foreground.activate(foreground.applicationB)
      #expect(content.displayedPasteTarget === foreground.applicationA)
      #expect(!foreground.monitor.isPasteTargetPinned)
    }
    ctx.paster.onPasteAttempt = {
      #expect(content.displayedPasteTarget === foreground.applicationA)
      #expect(!foreground.monitor.isPasteTargetPinned)
    }
    if outcome == .pasteFailed {
      ctx.paster.errorToThrow = ClipboardPasterError.failedToCreateCGEvent
    }

    let confirmation = try #require(ctx.controller.confirm())
    await confirmation.value
    engine.onStop = nil

    if outcome == .pasted {
      #expect(ctx.paster.pastedTexts == ["processed: hello"])
      #expect(!ctx.appState.isInputPanelVisible)
      ctx.controller.showPanel()
    } else {
      #expect(ctx.paster.pastedTexts.isEmpty)
      #expect(ctx.appState.inputPanel.isEditing)
    }
    let expectedTargets =
      outcome == .scriptFailed ? [] : [foreground.applicationA.processIdentifier]
    #expect(ctx.paster.pastedApplications.map(\.processIdentifier) == expectedTargets)
    #expect(content.displayedPasteTarget === foreground.applicationB)
  }

  @Test func pinAtInputStartAppliesOnlyWhenOpeningANewRound() async {
    let ctx = makeController()
    ctx.appState.settings.voiceInput.isVoiceInputEnabled = false
    let paste = ctx.appState.settings.paste
    let monitor = ctx.foreground.monitor
    ctx.controller.showPanel()

    paste.pinsApplicationAtInputStart = true
    ctx.controller.showPanel()
    #expect(!monitor.isPasteTargetPinned)
    ctx.controller.cancel()
    ctx.controller.showPanel()
    #expect(monitor.isPasteTargetPinned)
    #expect(monitor.displayedPasteTarget === ctx.foreground.applicationA)
    ctx.foreground.activate(ctx.foreground.applicationB)
    paste.pinsApplicationAtInputStart = false
    ctx.controller.showPanel()
    #expect(monitor.isPasteTargetPinned)
    #expect(monitor.displayedPasteTarget === ctx.foreground.applicationA)
    ctx.appState.setInputText("pinned")
    await ctx.controller.confirm()?.value

    ctx.controller.showPanel()
    #expect(!monitor.isPasteTargetPinned)
    #expect(monitor.displayedPasteTarget === ctx.foreground.applicationB)
    #expect(ctx.paster.pastedTexts == ["pinned"])
    #expect(ctx.paster.pastedApplications.first === ctx.foreground.applicationA)
  }

  @Test(arguments: [false, true])
  func pinAtInputStartCanUseThePreviousApplicationWhenKoechoIsFrontmost(
    observeAnotherApplication: Bool
  ) async {
    let reader = MockSelectedTextReader()
    let ctx = makeController(selectedTextReader: reader)
    ctx.appState.settings.voiceInput.isVoiceInputEnabled = false
    ctx.appState.settings.paste.pinsApplicationAtInputStart = true
    if observeAnotherApplication {
      ctx.foreground.activate(ctx.foreground.applicationB)
    }
    ctx.foreground.activate(.current)
    ctx.controller.showPanel()

    let target =
      observeAnotherApplication ? ctx.foreground.applicationB : ctx.foreground.applicationA
    #expect(ctx.foreground.monitor.isPasteTargetPinned)
    #expect(ctx.foreground.monitor.displayedPasteTarget === target)
    #expect(reader.readPIDs == [NSRunningApplication.current.processIdentifier])
    ctx.appState.setInputText("from settings")
    await ctx.controller.confirm()?.value
    #expect(ctx.paster.pastedApplications.first === target)
  }

  @Test(arguments: [false, true])
  func emptyInitialPinCapturesAnExternalApplicationAfterNoTarget(
    notifyBeforeConfirm: Bool
  ) async {
    let foreground = MockForegroundApplications()
    foreground.frontmostApplication = .current
    let ctx = makeController(foreground: foreground)
    ctx.appState.settings.voiceInput.isVoiceInputEnabled = false
    ctx.appState.settings.paste.pinsApplicationAtInputStart = true
    ctx.controller.showPanel()
    ctx.appState.setInputText("draft")

    #expect(foreground.monitor.isPasteTargetPinned)
    #expect(foreground.monitor.displayedPasteTarget == nil)
    await ctx.controller.confirm()?.value
    #expect(ctx.paster.pastedTexts.isEmpty)
    #expect(ctx.appState.isInputPanelVisible)
    #expect(ctx.appState.inputText == "draft")
    #expect(ctx.appState.errorMessage == String(localized: "No paste target application"))

    if notifyBeforeConfirm {
      foreground.activate(foreground.applicationA)
      foreground.activate(foreground.applicationB)
      #expect(foreground.monitor.displayedPasteTarget === foreground.applicationA)
    } else {
      foreground.frontmostApplication = foreground.applicationA
    }
    await ctx.controller.confirm()?.value
    #expect(ctx.paster.pastedTexts == ["draft"])
    #expect(ctx.paster.pastedApplications.first === foreground.applicationA)
  }

  @Test func emptyInitialPinCanBeRemovedBeforeAnApplicationActivates() async {
    let foreground = MockForegroundApplications()
    foreground.frontmostApplication = .current
    let ctx = makeController(foreground: foreground)
    ctx.appState.settings.voiceInput.isVoiceInputEnabled = false
    ctx.appState.settings.paste.pinsApplicationAtInputStart = true
    ctx.controller.showPanel()
    ctx.controller.togglePasteTargetPin(for: nil)

    #expect(!foreground.monitor.isPasteTargetPinned)
    foreground.activate(foreground.applicationA)
    foreground.activate(foreground.applicationB)
    #expect(foreground.monitor.displayedPasteTarget === foreground.applicationB)
    ctx.appState.setInputText("following")
    await ctx.controller.confirm()?.value
    #expect(ctx.paster.pastedTexts == ["following"])
    #expect(ctx.paster.pastedApplications.first === foreground.applicationB)
  }

  @Test func pinnedConfirmKeepsTheRenderedTargetThroughVoiceStopAndAutoScript() async throws {
    let engine = MockVoiceInputEngine()
    let ctx = makeController(makeEngine: { engine })
    let script = Script(name: "Prefix", scriptPath: "printf 'processed: '; cat")
    ctx.appState.settings.script.scripts = [script]
    ctx.appState.settings.script.autoRunScriptId = script.id
    ctx.controller.showPanel()
    await Task.yield()
    ctx.appState.setInputText("hello")

    let displayed = try #require(ctx.foreground.monitor.displayedPasteTarget)
    #expect(displayed === ctx.foreground.applicationA)
    ctx.foreground.activate(ctx.foreground.applicationB)
    #expect(ctx.foreground.monitor.displayedPasteTarget === ctx.foreground.applicationB)
    ctx.controller.togglePasteTargetPin(for: displayed)
    #expect(ctx.foreground.monitor.displayedPasteTarget === displayed)
    #expect(ctx.foreground.monitor.isPasteTargetPinned)
    engine.onStop = {
      ctx.foreground.activate(.current)
      ctx.controller.togglePasteTargetPin(for: displayed)
      #expect(ctx.foreground.monitor.isPasteTargetPinned)
    }

    await ctx.controller.confirm()?.value
    engine.onStop = nil

    #expect(ctx.paster.pastedTexts == ["processed: hello"])
    #expect(ctx.paster.pastedApplications.first === ctx.foreground.applicationA)
  }

  @Test func terminatedPinnedTargetDoesNotFallBackToTheCurrentApplication() async throws {
    let ctx = makeController()
    ctx.appState.settings.voiceInput.isVoiceInputEnabled = false
    ctx.controller.showPanel()
    let displayed = try #require(ctx.foreground.monitor.displayedPasteTarget)
    ctx.controller.togglePasteTargetPin(for: displayed)
    ctx.foreground.activate(ctx.foreground.applicationB)
    ctx.appState.setInputText("draft")
    ctx.paster.errorToThrow = ClipboardPasterError.targetAppTerminated

    await ctx.controller.confirm()?.value

    #expect(ctx.paster.pastedApplications.map(\.processIdentifier) == [displayed.processIdentifier])
    #expect(ctx.paster.pastedTexts.isEmpty)
    #expect(ctx.appState.isInputPanelVisible)
    #expect(ctx.appState.inputText == "draft")
    #expect(ctx.appState.errorMessage != nil)
  }

  @Test func unpinUsesTheLatestExternalActivationEvenWhenKoechoIsFrontmost() async throws {
    let ctx = makeController()
    ctx.appState.settings.voiceInput.isVoiceInputEnabled = false
    ctx.controller.showPanel()
    ctx.appState.setInputText("hello")
    let displayed = try #require(ctx.foreground.monitor.displayedPasteTarget)
    ctx.controller.togglePasteTargetPin(for: displayed)
    ctx.foreground.activate(ctx.foreground.applicationB)
    ctx.foreground.activate(.current)

    #expect(ctx.foreground.monitor.displayedPasteTarget === displayed)
    ctx.controller.togglePasteTargetPin(for: displayed)
    #expect(ctx.foreground.monitor.displayedPasteTarget === ctx.foreground.applicationB)
    #expect(!ctx.foreground.monitor.isPasteTargetPinned)
    await ctx.controller.confirm()?.value

    #expect(ctx.paster.pastedTexts == ["hello"])
    #expect(ctx.paster.pastedApplications.first === ctx.foreground.applicationB)
  }

  @Test(arguments: [false, true])
  func aNewPanelRoundDoesNotInheritThePreviousPin(confirmFirstRound: Bool) async throws {
    let ctx = makeController()
    ctx.appState.settings.voiceInput.isVoiceInputEnabled = false
    ctx.controller.showPanel()
    let displayed = try #require(ctx.foreground.monitor.displayedPasteTarget)
    ctx.controller.togglePasteTargetPin(for: displayed)
    ctx.foreground.activate(ctx.foreground.applicationB)
    if confirmFirstRound {
      ctx.appState.setInputText("first")
      await ctx.controller.confirm()?.value
    } else {
      ctx.controller.cancel()
    }

    ctx.controller.showPanel()
    #expect(!ctx.foreground.monitor.isPasteTargetPinned)
    #expect(ctx.foreground.monitor.displayedPasteTarget === ctx.foreground.applicationB)
    ctx.appState.setInputText("second")
    await ctx.controller.confirm()?.value

    #expect(ctx.paster.pastedTexts == (confirmFirstRound ? ["first", "second"] : ["second"]))
    #expect(ctx.paster.pastedApplications.last === ctx.foreground.applicationB)
  }

  @Test func onlyTheCurrentPanelRoundCanSupplyAFallbackTarget() async {
    let ctx = makeController()
    ctx.appState.settings.voiceInput.isVoiceInputEnabled = false
    ctx.controller.showPanel()
    ctx.foreground.activate(.current)
    ctx.appState.setInputText("first")
    await ctx.controller.confirm()?.value

    ctx.controller.showPanel()
    ctx.appState.setInputText("second")
    await ctx.controller.confirm()?.value

    #expect(ctx.paster.pastedTexts == ["first"])
    #expect(ctx.paster.pastedApplications.map(\.processIdentifier) == [
      ctx.foreground.applicationA.processIdentifier
    ])
    #expect(ctx.appState.isInputPanelVisible)
    #expect(ctx.appState.inputText == "second")
    #expect(ctx.appState.errorMessage == String(localized: "No paste target application"))
  }

  @Test func shortcutsPressedDuringConfirmationDoNotRunAfterFailure() async throws {
    let engine = MockVoiceInputEngine()
    let ctx = makeController(makeEngine: { engine })
    let voice = ctx.appState.settings.voiceInput
    let voiceKey = ShortcutKey(modifiers: [.control], character: "v")!
    let scriptKey = ShortcutKey(modifiers: [.control], character: "p")!
    let script = Script(name: "Prompt", scriptPath: "cat", shortcutKey: scriptKey, requiresPrompt: true)
    voice.isVoiceInputEnabled = true
    voice.voiceInputShortcutKey = voiceKey
    ctx.appState.settings.script.scripts = [script]
    ctx.controller.showPanel()
    await Task.yield()
    let view = try #require(findVoiceInputTextView(in: ctx.controller))
    view.replaceText("hello")
    ctx.appState.setInputText("hello")
    ctx.paster.errorToThrow = ClipboardPasterError.accessibilityNotTrusted

    let finishStop = AsyncStream<Void>.makeStream()
    defer { finishStop.continuation.finish() }
    let panel = ctx.controller.panel
    engine.onStop = {
      guard engine.stopCallCount == 1 else { return }
      for await _ in finishStop.stream { break }
      #expect(panel.onShortcutKey?(voiceKey) == true)
      #expect(panel.onShortcutKey?(scriptKey) == true)
    }
    let confirmation = try #require(ctx.controller.confirm())
    try #require(engine.state == .stopping)
    finishStop.continuation.finish()
    await confirmation.value
    await ctx.controller.voiceShortcutTask?.value
    await ctx.controller.shortcutScriptTask?.value

    #expect(ctx.appState.isInputPanelVisible)
    #expect(view.isEditable)
    #expect(ctx.paster.pastedTexts.isEmpty)
    #expect(voice.isVoiceInputEnabled)
    #expect(engine.stopCallCount == 1)
    #expect(ctx.appState.promptScript == nil)

    #expect(panel.onShortcutKey?(voiceKey) == true)
    await ctx.controller.voiceShortcutTask?.value
    #expect(!voice.isVoiceInputEnabled)
    #expect(panel.onShortcutKey?(scriptKey) == true)
    await ctx.controller.shortcutScriptTask?.value
    #expect(ctx.appState.promptScript == script)
  }

  @Test func confirmationRejectsEditingAndPanelCommandsDuringSpeechStop() async throws {
    let engine = MockVoiceInputEngine()
    let ctx = makeController(makeEngine: { engine })
    let voice = ctx.appState.settings.voiceInput
    let replacement = ctx.appState.settings.replacement
    let scripts = ctx.appState.settings.script
    let voiceKey = ShortcutKey(modifiers: [.control], character: "v")!
    let cycleKey = ShortcutKey(modifiers: [.control], character: "a")!
    let manualKey = ShortcutKey(modifiers: [.control], character: "p")!
    voice.isVoiceInputEnabled = true
    voice.voiceInputShortcutKey = voiceKey
    replacement.isAutoReplacementEnabled = false
    replacement.replacementRules = [ReplacementRule(pattern: "hello", replacement: "changed")]
    scripts.scripts = [
      Script(name: "Automatic", scriptPath: "tr a-z A-Z"),
      Script(name: "Prompt", scriptPath: "cat", shortcutKey: manualKey, requiresPrompt: true),
    ]
    scripts.autoRunShortcutKey = cycleKey
    let menu = AutoRunScriptMenuContent(
      scriptSettings: scripts, onSelect: ctx.appState.selectAutoRunScript)
    let automaticSelection = menu.selection(for: scripts.scripts.first?.id)
    let noSelection = menu.selection(for: nil)
    let settingsToggle = VoiceInputSection(
      appState: ctx.appState,
      onChangeRecognition: ctx.controller.changeRecognition,
      languages: testInputPanelLanguages()
    ).voiceInputEnabled

    ctx.controller.showPanel()
    await Task.yield()
    let view = try #require(findVoiceInputTextView(in: ctx.controller))
    let panel = ctx.controller.panel
    ctx.appState.setInputText("hello")
    view.replaceText("hello", selecting: NSRange(location: 5, length: 0))
    ctx.controller.voiceCoordinator.handleCursorMoved(5)

    let finishStop = AsyncStream<Void>.makeStream()
    defer { finishStop.continuation.finish() }
    engine.onStop = {
      guard engine.stopCallCount == 1 else { return }
      for await _ in finishStop.stream { break }
    }
    let confirm = try #require(ctx.controller.confirm())
    try #require(engine.state == .stopping)
    #expect(!view.isEditable)
    view.insertText("!", replacementRange: NSRange(location: NSNotFound, length: 0))
    #expect(view.string == "hello")

    #expect(panel.onShortcutKey?(ShortcutKey(modifiers: [.command], character: "r")!) == true)
    #expect(panel.onShortcutKey?(ShortcutKey(modifiers: [.command, .shift], character: "r")!) == true)
    #expect(view.string == "hello")

    #expect(panel.onShortcutKey?(voiceKey) == true)
    await ctx.controller.voiceShortcutTask?.value
    #expect(voice.isVoiceInputEnabled)
    await ctx.controller.toggleVoiceInput()
    #expect(voice.isVoiceInputEnabled)
    settingsToggle.wrappedValue = false
    #expect(voice.isVoiceInputEnabled)
    #expect(engine.stopCallCount == 1)

    #expect(panel.onShortcutKey?(manualKey) == true)
    await ctx.controller.shortcutScriptTask?.value
    #expect(ctx.appState.promptScript == nil)

    #expect(panel.onShortcutKey?(cycleKey) == true)
    #expect(scripts.autoRunScriptId == nil)
    automaticSelection.wrappedValue = true
    #expect(scripts.autoRunScriptId == nil)

    engine.delegate?.voiceInput(didUpdateVolatile: " wor")
    let pendingRange = try #require(view.volatileRange)
    #expect(!view.shouldChangeText(in: NSRange(location: 0, length: 0), replacementString: "!"))
    #expect(view.volatileRange == pendingRange)
    view.setSelectedRange(NSRange(location: 0, length: 0))
    engine.delegate?.voiceInput(didFinalize: " world")

    finishStop.continuation.finish()
    await confirm.value
    #expect(ctx.paster.pastedTexts == ["hello world"])

    ctx.controller.showPanel()
    await Task.yield()
    #expect(view.isEditable)
    view.insertText("next", replacementRange: NSRange(location: NSNotFound, length: 0))
    #expect(view.string == "next")
    #expect(panel.onShortcutKey?(cycleKey) == true)
    #expect(scripts.autoRunScriptId == scripts.scripts.first?.id)
    noSelection.wrappedValue = true
    #expect(scripts.autoRunScriptId == nil)
    #expect(panel.onShortcutKey?(manualKey) == true)
    await ctx.controller.shortcutScriptTask?.value
    #expect(ctx.appState.promptScript == scripts.scripts.last)
    settingsToggle.wrappedValue = false
    #expect(!voice.isVoiceInputEnabled)
  }

  @Test(arguments: [false, true])
  func confirmationKeepsAcceptedScriptAndFinalizesIMEAndSpeech(autoRun: Bool) async throws {
    let engine = MockVoiceInputEngine()
    let ctx = makeController(makeEngine: { engine })
    let original = Script(name: "Upper", scriptPath: "tr a-z A-Z")
    let other = Script(name: "Other", scriptPath: "echo other")
    let scripts = ctx.appState.settings.script
    scripts.scripts = [original, other]
    scripts.autoRunScriptId = autoRun ? original.id : nil
    ctx.controller.showPanel()
    await Task.yield()
    let view = try #require(findVoiceInputTextView(in: ctx.controller))
    view.setMarkedText(
      "こんにちは", selectedRange: NSRange(location: 5, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    try #require(view.hasMarkedText())
    ctx.controller.voiceCoordinator.handleCursorMoved(5)

    let finishStop = AsyncStream<Void>.makeStream()
    defer { finishStop.continuation.finish() }
    engine.onStop = { for await _ in finishStop.stream { break } }
    let confirm = try #require(ctx.controller.confirm())
    try #require(engine.state == .stopping)
    #expect(!view.hasMarkedText())
    #expect(ctx.appState.inputText == "こんにちは")
    view.setMarkedText(
      "追加", selectedRange: NSRange(location: 2, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    #expect(!view.hasMarkedText())
    #expect(view.string == "こんにちは")
    await Task.yield()
    scripts.autoRunScriptId = other.id
    engine.delegate?.voiceInput(didFinalize: " world")
    finishStop.continuation.finish()
    await confirm.value

    #expect(ctx.paster.pastedTexts == [autoRun ? "こんにちは WORLD" : "こんにちは world"])
  }

  @Test func confirmSkipsAutoRunAfterSelectedScriptRequiresPrompt() async throws {
    let ctx = makeController()
    ctx.appState.settings.voiceInput.isVoiceInputEnabled = false
    defer { ctx.controller.panel.close() }
    let scripts = ctx.appState.settings.script
    var selected = Script(name: "Upper", scriptPath: "tr a-z A-Z")
    let other = Script(name: "Other", scriptPath: "echo other")
    scripts.scripts = [selected, other]
    scripts.autoRunScriptId = selected.id
    let menu = AutoRunScriptMenuContent(
      scriptSettings: scripts, onSelect: ctx.appState.selectAutoRunScript)
    try #require(menu.selection(for: selected.id).wrappedValue)

    selected.requiresPrompt = true
    scripts.updateScript(selected)
    #expect(menu.selection(for: nil).wrappedValue)
    #expect(!menu.selection(for: other.id).wrappedValue)

    selected.requiresPrompt = false
    scripts.updateScript(selected)
    ctx.controller.showPanel()
    await Task.yield()
    let view = try #require(findVoiceInputTextView(in: ctx.controller))
    view.replaceText("hello")
    ctx.appState.setInputText("hello")
    let confirmation = try #require(ctx.controller.confirm())
    await confirmation.value

    #expect(ctx.paster.pastedTexts == ["hello"])
  }

  @Test func reusedControllerUsesLatestPasteDelay() async throws {
    let ctx = makeController()
    ctx.appState.settings.voiceInput.isVoiceInputEnabled = false
    ctx.appState.settings.paste.pasteDelay = 2
    defer { ctx.controller.panel.close() }

    for (delay, text) in [(2.0, "first"), (10.0, "second")] {
      ctx.appState.settings.paste.pasteDelay = delay
      ctx.controller.showPanel()
      await Task.yield()
      let textView = try #require(findVoiceInputTextView(in: ctx.controller))
      textView.replaceText(text)
      ctx.appState.setInputText(text)
      await ctx.controller.confirm()?.value
    }

    #expect(ctx.paster.pastedTexts == ["first", "second"])
    #expect(ctx.paster.pastedDelays == [2, 10])
  }

  @Test func escapeWithPromptDuringSpeechStopCancelsConfirmation() async throws {
    let engine = MockVoiceInputEngine()
    let ctx = makeController(makeEngine: { engine })
    let shortcut = ShortcutKey(modifiers: [.control], character: "p")!
    let script = Script(name: "Prompt", scriptPath: "cat", shortcutKey: shortcut, requiresPrompt: true)
    ctx.appState.settings.script.scripts = [script]
    ctx.appState.settings.script.autoRunScriptId = nil
    ctx.appState.settings.voiceInput.isVoiceInputEnabled = true
    ctx.appState.settings.history.isHistoryEnabled = true
    ctx.controller.showPanel()
    await Task.yield()
    let view = try #require(findVoiceInputTextView(in: ctx.controller))
    view.replaceText("hello")
    ctx.appState.setInputText("hello")

    let panel = ctx.controller.panel
    try #require(panel.onShortcutKey?(shortcut) == true)
    await ctx.controller.shortcutScriptTask?.value
    try #require(ctx.appState.promptScript == script)
    let speechDelegate = try #require(engine.delegate)

    let finishStop = AsyncStream<Void>.makeStream()
    defer { finishStop.continuation.finish() }
    engine.onStop = { for await _ in finishStop.stream { break } }
    let confirmation = try #require(ctx.controller.confirm())
    try #require(engine.state == .stopping)
    try #require(ctx.appState.promptScript == script)

    panel.cancelOperation(nil)
    #expect(!panel.isVisible)
    speechDelegate.voiceInput(didFinalize: " world")
    finishStop.continuation.finish()
    await confirmation.value

    #expect(ctx.paster.pastedTexts.isEmpty)
    #expect(ctx.historyStore.entries.isEmpty)
  }

  @Test(arguments: ["hello", ""])
  func repeatedConfirmWaitsForFinalSpeech(initialText: String) async throws {
    let engine = MockVoiceInputEngine()
    let ctx = makeController(makeEngine: { engine })
    ctx.controller.showPanel()
    await Task.yield()
    let textView = try #require(findVoiceInputTextView(in: ctx.controller))
    textView.replaceText(initialText)
    ctx.appState.setInputText(initialText)

    let stopStarted = AsyncStream<Void>.makeStream()
    let finishStop = AsyncStream<Void>.makeStream()
    engine.onStop = {
      guard engine.stopCallCount == 1 else { return }
      stopStarted.continuation.yield(())
      for await _ in finishStop.stream { break }
    }
    defer {
      stopStarted.continuation.finish()
      finishStop.continuation.finish()
    }
    let confirmTask = try #require(ctx.controller.confirm())
    ctx.foreground.frontmostApplication = ctx.foreground.applicationB
    for await _ in stopStarted.stream { break }

    #expect(ctx.controller.confirm() == nil)
    #expect(ctx.controller.confirm() == nil)
    #expect(ctx.appState.isInputPanelVisible)
    #expect(ctx.paster.pastedTexts.isEmpty)
    #expect(ctx.paster.restoreClipboardCallCount == 0)
    #expect(textView.string == initialText)

    textView.setSelectedRange(NSRange(location: (initialText as NSString).length, length: 0))
    ctx.controller.voiceCoordinator.handleCursorMoved((initialText as NSString).length)
    ctx.controller.voiceCoordinator.voiceInput(didFinalize: " world")
    finishStop.continuation.yield(())
    await confirmTask.value

    let expected = initialText.isEmpty ? "world" : "hello world"
    #expect(ctx.paster.pastedTexts == [expected])
    #expect(ctx.paster.pastedApplications.first === ctx.foreground.applicationA)
    #expect(ctx.historyStore.entries.map(\.text) == [expected])
    #expect(ctx.appState.lastContent == expected)
    #expect(!ctx.appState.isInputPanelVisible)

    ctx.controller.showPanel()
    await Task.yield()
    textView.replaceText("next")
    ctx.appState.setInputText("next")
    ctx.foreground.activate(ctx.foreground.applicationB)
    await ctx.controller.confirm()?.value
    #expect(ctx.paster.pastedTexts == [expected, "next"])
    #expect(ctx.paster.pastedApplications.map(\.processIdentifier) == [
      ctx.foreground.applicationA.processIdentifier, ctx.foreground.applicationB.processIdentifier,
    ])
  }

  enum RecognitionSwitchFinal: CaseIterable {
    case none, empty, complete

    var text: String? {
      switch self {
      case .none: nil
      case .empty: ""
      case .complete: "whole phrase"
      }
    }
  }

  enum RecognitionSwitchEdit {
    case untouched, incorporated, edited, partiallyDeleted, deleted, deletedWithSurroundingText
    case deletedInStepsAfterMoving, nextUtteranceAfterDeletion
  }

  @Test(
    arguments: [true, false],
    [RecognitionSwitchEdit.untouched, .incorporated, .edited, .deleted].flatMap { edit in
      RecognitionSwitchFinal.allCases.map { (edit: edit, result: $0) }
    } + [RecognitionSwitchEdit.partiallyDeleted, .deletedWithSurroundingText, .deletedInStepsAfterMoving,
         .nextUtteranceAfterDeletion].map { edit in
      (edit: edit, result: RecognitionSwitchFinal.complete)
    }
  )
  func recognitionSwitchFinishesBeforeConfirmation(
    changesLanguage: Bool, speech: (edit: RecognitionSwitchEdit, result: RecognitionSwitchFinal)
  ) async throws {
    let ctx = makeController()
    ctx.controller.panel.animationBehavior = .none
    ctx.appState.settings.voiceInput.speechAnalyzerLocale = "ja-JP"
    ctx.appState.settings.script.autoRunScriptId = nil
    ctx.controller.showPanel()
    await Task.yield()
    let engine = try #require(ctx.controller.voiceCoordinator.engine as? MockVoiceInputEngine)
    let view = try #require(findVoiceInputTextView(in: ctx.controller))
    view.insertText("before|after", replacementRange: NSRange(location: 0, length: 0))
    let speechRange = NSRange(location: "before|".utf16.count, length: "draft".utf16.count)
    view.setSelectedRange(NSRange(location: speechRange.location, length: 0))
    engine.delegate?.voiceInput(didUpdateVolatile: "draft")
    try #require(view.string == "before|draftafter")

    let finishStop = AsyncStream<Void>.makeStream()
    defer { finishStop.continuation.finish() }
    engine.onStop = {
      for await _ in finishStop.stream { break }
    }
    let switchTask = Task.immediate { @MainActor in
      if changesLanguage {
        await ctx.controller.selectLanguage("en-US")
      } else {
        await ctx.controller.toggleVoiceInput()
      }
    }
    try #require(engine.state == .stopping)
    #expect(ctx.appState.inputText == "before|after")
    #expect(view.volatileRange != nil)

    switch speech.edit {
    case .untouched:
      engine.delegate?.voiceInput(didUpdateVolatile: "last draft")
      #expect(view.string == "before|last draftafter")
    case .incorporated:
      let caret = NSRange(location: NSMaxRange(speechRange), length: 0)
      view.setSelectedRanges([NSValue(range: caret)], affinity: .downstream, stillSelecting: false)
    case .edited:
      view.insertText("edited", replacementRange: speechRange)
      view.setSelectedRange(NSRange(location: speechRange.location + "edited".utf16.count, length: 0))
    case .partiallyDeleted:
      view.setSelectedRange(NSRange(location: speechRange.location, length: 1))
      view.deleteBackward(nil)
      view.setSelectedRange(NSRange(location: speechRange.location, length: 0))
      try #require(view.string == "before|raftafter")
    case .deleted, .nextUtteranceAfterDeletion:
      view.insertText("", replacementRange: speechRange)
      view.setSelectedRange(NSRange(location: speechRange.location, length: 0))
      try #require(view.string == "before|after")
    case .deletedWithSurroundingText:
      view.setSelectedRange(NSRange(location: speechRange.location - 1, length: speechRange.length + 2))
      view.deleteBackward(nil)
      view.setSelectedRange(NSRange(location: speechRange.location - 1, length: 0))
      try #require(view.string == "beforefter")
    case .deletedInStepsAfterMoving:
      view.insertText("X", replacementRange: NSRange(location: 0, length: 0))
      let movedStart = speechRange.location + 1
      view.setSelectedRange(NSRange(location: movedStart, length: 2))
      view.deleteBackward(nil)
      try #require(view.string == "Xbefore|aftafter")
      view.setSelectedRange(NSRange(location: movedStart, length: speechRange.length - 2))
      view.deleteBackward(nil)
      view.insertText("typed", replacementRange: NSRange(location: movedStart, length: 0))
      try #require(view.string == "Xbefore|typedafter")
    }
    if let final = speech.result.text {
      if speech.edit == .nextUtteranceAfterDeletion {
        engine.delegate?.voiceInputDidAdvancePastPreview()
      }
      let finalText = speech.edit == .nextUtteranceAfterDeletion && speech.result == .complete ? "draft" : final
      engine.delegate?.voiceInput(didFinalize: finalText)
    }
    finishStop.continuation.finish()
    await switchTask.value

    let expected = switch (speech.edit, speech.result) {
    case (.untouched, .none): "before|last draftafter"
    case (.untouched, .empty), (.deleted, _), (.nextUtteranceAfterDeletion, _): "before|after"
    case (.untouched, .complete): "before|whole phraseafter"
    case (.deletedWithSurroundingText, _): "beforefter"
    case (.deletedInStepsAfterMoving, _): "Xbefore|typedafter"
    case (.incorporated, _): "before|draftafter"
    case (.edited, _): "before|editedafter"
    case (.partiallyDeleted, _): "before|raftafter"
    }
    #expect(view.isEditable)
    #expect(view.volatileRange == nil)
    #expect(view.finalizedString == expected)
    #expect(ctx.appState.inputText == expected)
    let confirmation = try #require(ctx.controller.confirm())
    await confirmation.value
    #expect(ctx.paster.pastedTexts == [expected])
  }

  enum NextSectionMoment: CaseIterable {
    case editing, confirming, turningVoiceOff, changingLanguage
  }

  @Test(arguments: NextSectionMoment.allCases, [true, false])
  func shownSpeechSurvivesWhenRecognitionMovesToNextSection(moment: NextSectionMoment, nextIsEmpty: Bool) async throws {
    let ctx = makeController()
    ctx.appState.settings.voiceInput.speechAnalyzerLocale = "ja-JP"
    ctx.appState.settings.script.autoRunScriptId = nil
    ctx.controller.showPanel()
    await Task.yield()
    let engine = try #require(ctx.controller.voiceCoordinator.engine as? MockVoiceInputEngine)
    let view = try #require(findVoiceInputTextView(in: ctx.controller))
    view.insertText("before|after", replacementRange: NSRange(location: 0, length: 0))
    view.setSelectedRange(NSRange(location: "before|".utf16.count, length: 0))
    engine.delegate?.voiceInput(didUpdateVolatile: "first")
    try #require(view.string == "before|firstafter")

    let moveToNextSection = { [weak engine] in
      engine?.delegate?.voiceInputDidAdvancePastPreview()
      engine?.delegate?.voiceInput(didFinalize: nextIsEmpty ? "" : " second")
    }
    engine.onStop = { moveToNextSection() }
    switch moment {
    case .editing:
      moveToNextSection()
      engine.onStop = nil
    case .confirming:
      break
    case .turningVoiceOff:
      await ctx.controller.toggleVoiceInput()
    case .changingLanguage:
      await ctx.controller.selectLanguage("en-US")
    }
    await ctx.controller.confirm()?.value

    #expect(ctx.paster.pastedTexts == [nextIsEmpty ? "before|firstafter" : "before|first secondafter"])
  }

  @Test func shownPromptSpeechSurvivesWhenRecognitionMovesToNextSection() async throws {
    let (ctx, engine, _, shortcut) = try await makePromptRestartContext()
    try await openPrompt(in: ctx, shortcut: shortcut)
    engine.delegate?.voiceInput(didUpdateVolatile: "first")

    engine.delegate?.voiceInputDidAdvancePastPreview()
    engine.delegate?.voiceInput(didFinalize: " second")

    #expect(ctx.appState.promptText == "first second")
    #expect(ctx.appState.volatilePromptText.isEmpty)
  }

  @Test func recognitionSwitchAppliesAutomaticReplacementToFinalSpeech() async throws {
    let ctx = makeController()
    ctx.appState.settings.voiceInput.isVoiceInputEnabled = true
    ctx.appState.settings.replacement.isAutoReplacementEnabled = true
    ctx.appState.settings.replacement.addReplacementRule(
      ReplacementRule(pattern: "sentence", replacement: "replacement"))
    ctx.controller.showPanel()
    await Task.yield()
    let engine = try #require(ctx.controller.voiceCoordinator.engine as? MockVoiceInputEngine)
    let view = try #require(findVoiceInputTextView(in: ctx.controller))
    let finish = AsyncStream<Void>.makeStream()
    defer { finish.continuation.finish() }
    engine.onStop = {
      for await _ in finish.stream { break }
    }

    let disabling = Task.immediate { @MainActor in await ctx.controller.toggleVoiceInput() }
    try #require(engine.state == .stopping)
    engine.delegate?.voiceInput(didFinalize: "sentence")
    finish.continuation.finish()
    await disabling.value

    #expect(view.finalizedString == "replacement")
    #expect(ctx.appState.inputText == "replacement")
  }

  @Test(arguments: [true, false], RecognitionSwitchFinal.allCases)
  func disablingVoiceDuringLanguageSwitchSharesStop(
    confirmsDuringStop: Bool, result: RecognitionSwitchFinal
  ) async throws {
    let ctx = makeController()
    ctx.appState.settings.voiceInput.speechAnalyzerLocale = "ja-JP"
    ctx.appState.settings.script.autoRunScriptId = nil
    ctx.controller.showPanel()
    await Task.yield()
    let engine = try #require(ctx.controller.voiceCoordinator.engine as? MockVoiceInputEngine)
    let view = try #require(findVoiceInputTextView(in: ctx.controller))
    view.insertText("before|after", replacementRange: NSRange(location: 0, length: 0))
    view.setSelectedRange(NSRange(location: "before|".utf16.count, length: 0))
    engine.delegate?.voiceInput(didUpdateVolatile: "draft")
    try #require(view.string == "before|draftafter")

    let finishStop = AsyncStream<Void>.makeStream()
    defer { finishStop.continuation.finish() }
    engine.onStop = {
      for await _ in finishStop.stream { break }
    }
    let firstChange = Task.immediate { @MainActor in
      await ctx.controller.selectLanguage("en-US")
    }
    try #require(engine.state == .stopping)

    let disableVoice = Task.immediate { @MainActor in
      await ctx.controller.toggleVoiceInput()
    }
    #expect(engine.stopCallCount == 1)
    #expect(view.volatileRange != nil)
    #expect(ctx.appState.inputText == "before|after")
    let confirmationDuringStop = confirmsDuringStop ? ctx.controller.confirm() : nil
    try #require(!confirmsDuringStop || confirmationDuringStop != nil)

    engine.delegate?.voiceInput(didUpdateVolatile: "latest draft")
    if let final = result.text {
      engine.delegate?.voiceInput(didFinalize: final)
    }
    #expect(ctx.paster.pastedTexts.isEmpty)

    finishStop.continuation.finish()
    await firstChange.value
    await disableVoice.value

    let expected = switch result {
    case .none: "before|latest draftafter"
    case .empty: "before|after"
    case .complete: "before|whole phraseafter"
    }
    if !confirmsDuringStop {
      #expect(view.volatileRange == nil)
      #expect(view.finalizedString == expected)
      #expect(ctx.appState.inputText == expected)
    }
    #expect(ctx.controller.voiceCoordinator.engine === engine)
    #expect(engine.state == .idle)
    let confirmation = try #require(confirmationDuringStop ?? ctx.controller.confirm())
    await confirmation.value
    #expect(ctx.paster.pastedTexts == [expected])
  }

  @Test(
    arguments: [true, false],
    [true, false].flatMap { autoRun in
      RecognitionSwitchFinal.allCases.map { (autoRun: autoRun, result: $0) }
    }
  )
  func confirmationWaitsForSpeechDuringRecognitionSwitch(
    changesLanguage: Bool, confirmation: (autoRun: Bool, result: RecognitionSwitchFinal)
  ) async throws {
    var engines: [MockVoiceInputEngine] = []
    let ctx = makeController(makeEngine: {
      let engine = MockVoiceInputEngine()
      engines.append(engine)
      return engine
    })
    ctx.appState.settings.voiceInput.speechAnalyzerLocale = "ja-JP"
    if confirmation.autoRun {
      let script = Script(name: "Upper", scriptPath: "tr a-z A-Z")
      ctx.appState.settings.script.scripts = [script]
      ctx.appState.settings.script.autoRunScriptId = script.id
    }
    ctx.controller.showPanel()
    await Task.yield()
    let engine = try #require(engines.last)
    let textView = try #require(findVoiceInputTextView(in: ctx.controller))
    textView.insertText("before|after", replacementRange: NSRange(location: 0, length: 0))
    textView.setSelectedRange(NSRange(location: "before|".utf16.count, length: 0))
    engine.delegate?.voiceInput(didUpdateVolatile: "draft")
    try #require(textView.string == "before|draftafter")

    let finishStop = AsyncStream<Void>.makeStream()
    defer { finishStop.continuation.finish() }
    engine.onStop = {
      for await _ in finishStop.stream { break }
    }
    let engineCount = engines.count
    let switchTask = Task.immediate { @MainActor in
      if changesLanguage {
        await ctx.controller.selectLanguage("en-US")
      } else {
        await ctx.controller.toggleVoiceInput()
      }
    }
    try #require(engine.state == .stopping)

    let confirmTask = try #require(ctx.controller.confirm())
    #expect(ctx.paster.pastedTexts.isEmpty)
    #expect(ctx.appState.isInputPanelVisible)
    #expect(!textView.isEditable)
    #expect(textView.string == "before|draftafter")

    if let final = confirmation.result.text {
      engine.delegate?.voiceInput(didFinalize: final)
    }
    #expect(ctx.paster.pastedTexts.isEmpty)
    finishStop.continuation.finish()
    await switchTask.value
    await confirmTask.value

    let body = switch confirmation.result {
    case .none: "before|draftafter"
    case .empty: "before|after"
    case .complete: "before|whole phraseafter"
    }
    let expected = confirmation.autoRun ? body.uppercased() : body
    #expect(ctx.paster.pastedTexts == [expected])
    #expect(ctx.historyStore.entries.map(\.text) == [expected])
    #expect(!ctx.appState.isInputPanelVisible)
    #expect(engines.count == engineCount)
  }

  @Test func cancellingConfirmationDuringSwitchIsolatesReopenedPanel() async throws {
    var engines: [MockVoiceInputEngine] = []
    let ctx = makeController(makeEngine: {
      let engine = MockVoiceInputEngine()
      engines.append(engine)
      return engine
    })
    ctx.appState.settings.voiceInput.speechAnalyzerLocale = "ja-JP"
    ctx.controller.showPanel()
    await Task.yield()
    let oldEngine = try #require(engines.last)
    let textView = try #require(findVoiceInputTextView(in: ctx.controller))
    textView.replaceText("old")
    ctx.appState.setInputText("old")

    let finishOldStop = AsyncStream<Void>.makeStream()
    let finishCurrentStop = AsyncStream<Void>.makeStream()
    defer {
      finishOldStop.continuation.finish()
      finishCurrentStop.continuation.finish()
    }
    var isFirstStop = true
    oldEngine.onStop = {
      guard isFirstStop else { return }
      isFirstStop = false
      for await _ in finishOldStop.stream { break }
    }
    let switchTask = Task.immediate { @MainActor in await ctx.controller.selectLanguage("en-US") }
    try #require(oldEngine.state == .stopping)
    let oldConfirmation = try #require(ctx.controller.confirm())

    ctx.controller.cancel()
    ctx.controller.showPanel()
    await Task.yield()
    let currentEngine = try #require(engines.last)
    try #require(currentEngine !== oldEngine)
    textView.replaceText("new")
    ctx.appState.setInputText("new")
    currentEngine.onStop = {
      for await _ in finishCurrentStop.stream { break }
    }

    let currentConfirmation = try #require(ctx.controller.confirm())
    try #require(currentEngine.state == .stopping)
    ctx.foreground.activate(ctx.foreground.applicationB)
    finishOldStop.continuation.finish()
    await switchTask.value
    await oldConfirmation.value

    #expect(ctx.paster.pastedTexts.isEmpty)
    #expect(ctx.paster.pastedApplications.isEmpty)
    #expect(ctx.appState.isInputPanelVisible)
    #expect(textView.string == "new")
    #expect(!textView.isEditable)

    finishCurrentStop.continuation.finish()
    await currentConfirmation.value
    #expect(ctx.paster.pastedTexts == ["new"])
    #expect(ctx.paster.pastedApplications.first === ctx.foreground.applicationA)
    #expect(ctx.paster.pastedApplications.count == 1)
    #expect(ctx.historyStore.entries.map(\.text) == ["new"])
  }

  @Test func confirmSuccessClearsState() async {
    let paster = MockPaster()
    let ctx = makeController(paster: paster)

    ctx.controller.showPanel()
    ctx.appState.setInputText("hello")

    await ctx.controller.confirm()?.value

    #expect(ctx.appState.isInputPanelVisible == false)
    #expect(ctx.appState.inputText == "")
    #expect(ctx.appState.errorMessage == nil)
    #expect(paster.pastedTexts == ["hello"])
    #expect(ctx.appState.lastContent == "hello")
  }

  @Test func pasteFailureWithoutScriptUsesNormalReplacementOnRetry() async {
    let paster = MockPaster()
    paster.errorToThrow = ClipboardPasterError.accessibilityNotTrusted
    let ctx = makeController(paster: paster)
    ctx.appState.settings.replacement.isAutoReplacementEnabled = true
    ctx.appState.settings.replacement.addReplacementRule(
      ReplacementRule(pattern: "hello", replacement: "hello!"))

    ctx.controller.showPanel()
    ctx.appState.setInputText("hello")

    await ctx.controller.confirm()?.value

    #expect(ctx.appState.isInputPanelVisible)
    #expect(ctx.appState.inputText == "hello!")
    #expect(ctx.appState.errorMessage != nil)
    #expect(paster.restoreClipboardCallCount == 1)

    paster.errorToThrow = nil
    await ctx.controller.confirm()?.value

    #expect(paster.pastedTexts == ["hello!!"])
  }

  @Test(arguments: [false, true])
  func historySaveFailureAppearsOnNextOpenOnly(deferred: Bool) async throws {
    let defaults = TemporaryDefaultsSuite().open()
    let state = AppState(settings: Settings(defaults: defaults))
    state.settings.voiceInput.isVoiceInputEnabled = false
    state.settings.history.isHistoryEnabled = true
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("koecho-test-\(UUID())")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let ctx = makeController(appState: state, historyDirectory: dir)
    let blocker = dir.appendingPathComponent("history.json")
    try FileManager.default.createDirectory(at: blocker, withIntermediateDirectories: false)

    ctx.controller.showPanel()
    await Task.yield()
    let textView = try #require(findVoiceInputTextView(in: ctx.controller))
    textView.insertText("hello", replacementRange: NSRange(location: 0, length: 0))
    ctx.paster.suspendsPaste = true
    let confirmation = try #require(ctx.controller.confirm())
    await ctx.paster.waitForPasteStart()
    if deferred { ctx.controller.showPanel() }
    ctx.paster.finishPaste()
    await confirmation.value
    #expect(ctx.paster.pastedTexts == ["hello"])
    #expect(ctx.historyStore.entries.isEmpty)
    #expect(state.isInputPanelVisible == deferred)
    if !deferred {
      #expect(state.errorMessage == nil)
      try FileManager.default.removeItem(at: blocker)
      #expect(ctx.historyStore.purge(settings: state.settings.history) == .saved)
      #expect(
        HistoryView(historyStore: ctx.historyStore, historySettings: state.settings.history)
          .saveWarning == nil)
      ctx.controller.showPanel()
    }
    await Task.yield()
    #expect(ctx.controller.panel.isVisible)
    #expect(state.errorMessage == String(localized: "Could Not Save Previous History Entry"))
    textView.insertText("next", replacementRange: NSRange(location: 0, length: 0))
    #expect(state.errorMessage == nil)
    ctx.controller.cancel()
    ctx.controller.showPanel()
    #expect(state.errorMessage == nil)
  }

  @Test(arguments: [0, 3])
  func successfulPasteOpensOnlyOneRequestedPanel(openRequestCount: Int) async throws {
    let reader = MockSelectedTextReader()
    let engine = MockVoiceInputEngine()
    let ctx = makeController(selectedTextReader: reader, makeEngine: { engine })
    let script = Script(name: "Upper", scriptPath: "tr a-z A-Z")
    ctx.appState.settings.script.scripts = [script]
    ctx.appState.settings.script.autoRunScriptId = script.id
    ctx.appState.settings.voiceInput.isVoiceInputEnabled = true
    ctx.controller.showPanel()
    await Task.yield()
    let textView = try #require(findVoiceInputTextView(in: ctx.controller))
    let firstPID = ctx.foreground.applicationA.processIdentifier
    let nextPID = ctx.foreground.applicationB.processIdentifier
    let startsBeforePaste = engine.startCallCount
    textView.replaceText("hello")
    ctx.appState.setInputText("hello")
    ctx.paster.suspendsPaste = true

    let confirmation = try #require(ctx.controller.confirm())
    await ctx.paster.waitForPasteStart()
    reader.resultToReturn = SelectedTextResult(text: "next selection")
    reader.onRead = { [historyStore = ctx.historyStore] in
      #expect(historyStore.entries.map(\.text) == ["HELLO"])
      #expect(textView.isEditable)
    }
    for _ in 0..<openRequestCount { ctx.controller.showPanel() }

    #expect(!ctx.appState.isInputPanelVisible)
    #expect(!ctx.controller.panel.isVisible)
    #expect(ctx.appState.inputText.isEmpty)
    #expect(reader.readPIDs == [firstPID])
    #expect(engine.startCallCount == startsBeforePaste)
    #expect(ctx.historyStore.entries.isEmpty)
    #expect(ctx.paster.pastedApplications.map(\.processIdentifier) == [firstPID])

    ctx.foreground.activate(ctx.foreground.applicationB)
    ctx.paster.finishPaste()
    await confirmation.value
    await Task.yield()

    #expect(ctx.paster.pastedApplications.map(\.processIdentifier) == [firstPID])
    #expect(ctx.paster.pastedTexts == ["HELLO"])
    #expect(ctx.historyStore.entries.map(\.text) == ["HELLO"])
    let opened = openRequestCount > 0
    #expect(ctx.appState.isInputPanelVisible == opened)
    #expect(ctx.controller.panel.isVisible == opened)
    #expect(reader.readPIDs == (opened ? [firstPID, nextPID] : [firstPID]))
    #expect(engine.startCallCount == startsBeforePaste + (opened ? 1 : 0))
    #expect(ctx.appState.inputText == (opened ? "next selection" : ""))
    if opened {
      #expect(textView.string == "next selection")
      #expect(textView.isEditable)
      #expect(engine.state == .listening)
    }
  }

  @Test func pasteFailureWhileQuittingLeavesTheVolumeRestored() async throws {
    let ducker = MockVolumeDucker()
    let ctx = makeController(ducker: ducker)
    ctx.appState.settings.voiceInput.isVoiceInputEnabled = true
    ctx.controller.showPanel()
    ctx.appState.setInputText("draft")
    ctx.paster.suspendsPaste = true
    ctx.paster.errorToThrow = ClipboardPasterError.targetAppTerminated
    let confirmation = try #require(ctx.controller.confirm())
    await ctx.paster.waitForPasteStart()

    await ctx.controller.finishBeforeQuit()
    ctx.paster.finishPaste()
    await confirmation.value

    #expect(ctx.paster.restoreClipboardCallCount == 1)
    #expect(ducker.duckCallCount == 1)
  }

  @Test func stalePasteFailurePreservesTheCurrentEditorAndTarget() async throws {
    let ctx = makeController()
    let paster = ctx.paster
    ctx.appState.settings.voiceInput.isVoiceInputEnabled = false
    ctx.controller.showPanel()
    ctx.appState.setInputText("previous draft")
    paster.suspendsPaste = true
    paster.errorToThrow = ClipboardPasterError.targetAppTerminated
    let previousConfirmation = try #require(ctx.controller.confirm())
    await paster.waitForPasteStart()
    defer { paster.finishPaste() }

    guard case .pasting(let previous) = ctx.appState.inputPanel else {
      Issue.record("Expected the previous paste to be suspended")
      return
    }
    try #require(ctx.appState.advanceInputPanel(.finishPaste(previous.id, succeeded: true)) != nil)
    ctx.foreground.activate(ctx.foreground.applicationB)
    ctx.controller.showPanel()
    let currentRound = try #require(ctx.appState.inputPanel.visibleRound?.id)
    ctx.appState.setInputText("current draft")

    paster.finishPaste()
    await previousConfirmation.value

    #expect(ctx.appState.inputPanel.visibleRound?.id == currentRound)
    #expect(ctx.appState.inputText == "current draft")
    #expect(ctx.appState.errorMessage == nil)
    #expect(ctx.foreground.monitor.displayedPasteTarget === ctx.foreground.applicationB)
    #expect(paster.restoreClipboardCallCount == 0)
    #expect(ctx.historyStore.entries.isEmpty)
  }

  @Test(arguments: [
    ClipboardPasterError.accessibilityNotTrusted, ClipboardPasterError.failedToCreateCGEvent,
    ClipboardPasterError.targetAppTerminated, ClipboardPasterError.targetAppNotFrontmost,
    ClipboardPasterError.failedToWriteClipboard, URLError(.timedOut),
  ] as [any Error])
  func pasteFailureRestoresScriptInputAndAllowsRetry(error: any Error) async throws {
    let inputs = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: inputs) }
    let script = Script(name: "Prefix", scriptPath: """
      printf '>'
      tee -a '\(inputs.path)' && printf '\\n' >> '\(inputs.path)'
      """)
    let otherScript = Script(name: "Suffix", scriptPath: """
      tee -a '\(inputs.path)' && printf '<' && printf '\\n' >> '\(inputs.path)'
      """)
    let paster = MockPaster()
    paster.suspendsPaste = true
    let engine = MockVoiceInputEngine()
    let reader = MockSelectedTextReader()
    let ctx = makeController(paster: paster, selectedTextReader: reader, makeEngine: { engine })
    ctx.appState.settings.script.scripts = [script, otherScript]
    ctx.appState.settings.script.autoRunScriptId = script.id
    ctx.appState.settings.replacement.isAutoReplacementEnabled = true
    ctx.appState.settings.replacement.addReplacementRule(
      ReplacementRule(pattern: "draft", replacement: "draft!"))

    ctx.controller.showPanel()
    await Task.yield()
    let textView = try #require(findVoiceInputTextView(in: ctx.controller))
    let startCallCountBeforeFailure = engine.startCallCount
    let firstPID = ctx.foreground.applicationA.processIdentifier
    let retryPID = ctx.foreground.applicationB.processIdentifier
    textView.replaceText("  draft\n")
    ctx.appState.setInputText("  draft\n")
    let confirmation = try #require(ctx.controller.confirm())
    await paster.waitForPasteStart()
    ctx.foreground.activate(ctx.foreground.applicationB)
    ctx.foreground.activate(.current)
    ctx.controller.showPanel()
    ctx.controller.showPanel()
    #expect(!ctx.appState.isInputPanelVisible)
    #expect(paster.pastedApplications.map(\.processIdentifier) == [firstPID])
    paster.errorToThrow = error
    paster.finishPaste()
    await confirmation.value

    #expect(try String(contentsOf: inputs, encoding: .utf8) == "draft!\n")
    #expect(ctx.appState.isInputPanelVisible)
    #expect(ctx.controller.panel.isVisible)
    #expect(ctx.appState.inputText == "draft!")
    #expect(textView.string == "draft!")
    #expect(textView.isEditable)
    #expect(paster.pastedTexts.isEmpty)
    #expect(ctx.historyStore.entries.isEmpty)
    #expect(ctx.appState.lastContent == ">draft!")
    #expect(paster.restoreClipboardCallCount == 1)
    #expect(engine.startCallCount == startCallCountBeforeFailure + 1)
    #expect(reader.readPIDs == [firstPID])

    let errorMessage = switch error {
    case ClipboardPasterError.accessibilityNotTrusted:
      InputPanelController.pastePermissionMessage(for: ProcessInfo.processInfo.operatingSystemVersion)
    case ClipboardPasterError.failedToCreateCGEvent:
      String(localized: "Failed to simulate paste keystroke.")
    case ClipboardPasterError.targetAppTerminated:
      String(localized: "Paste target application has been terminated.")
    case ClipboardPasterError.targetAppNotFrontmost:
      String(localized: "Could not confirm that the paste target application is in front.")
    case ClipboardPasterError.failedToWriteClipboard:
      String(localized: "Could not write the text to the clipboard.")
    default:
      String(describing: error)
    }
    #expect(ctx.appState.errorMessage == errorMessage)

    ctx.foreground.frontmostApplication = nil
    #expect(ctx.controller.confirm() == nil)
    #expect(ctx.appState.errorMessage == String(localized: "No paste target application"))
    #expect(textView.string == "draft!")
    #expect(textView.isEditable)
    #expect(try String(contentsOf: inputs, encoding: .utf8) == "draft!\n")
    #expect(paster.pastedApplications.map(\.processIdentifier) == [firstPID])

    let changesScript = (error as? ClipboardPasterError) == .targetAppTerminated
    if changesScript {
      ctx.appState.settings.script.autoRunScriptId = otherScript.id
    }
    ctx.foreground.activate(.current)
    textView.setSelectedRange(NSRange(location: 0, length: 0))
    paster.errorToThrow = nil
    paster.suspendsPaste = false
    let retry = try #require(ctx.controller.confirm())
    await retry.value

    let sentText = changesScript ? "draft!<" : ">draft!"
    #expect(try String(contentsOf: inputs, encoding: .utf8) == "draft!\ndraft!\n")
    #expect(paster.pastedTexts == [sentText])
    #expect(paster.pastedApplications.map(\.processIdentifier) == [firstPID, retryPID])
    #expect(!ctx.appState.isInputPanelVisible)
    #expect(!ctx.controller.panel.isVisible)
    #expect(ctx.appState.inputText.isEmpty)
    #expect(ctx.appState.lastContent == sentText)
    #expect(ctx.historyStore.entries.map(\.text) == [sentText])
    #expect(reader.readPIDs == [firstPID])
    #expect(engine.startCallCount == startCallCountBeforeFailure + 1)
  }

  @Test(arguments: [true, false])
  func autoScriptFailureResumesEditingWithTheSelectedVoiceSetting(voiceEnabled: Bool) async throws {
    let engine = MockVoiceInputEngine()
    let ducker = MockVolumeDucker()
    let ctx = makeController(makeEngine: { engine }, ducker: ducker)
    let failure = Script(name: "Failure", scriptPath: "exit 7")
    ctx.appState.settings.script.scripts = [failure]
    ctx.appState.settings.script.autoRunScriptId = failure.id
    ctx.appState.settings.voiceInput.isVoiceInputEnabled = voiceEnabled
    ctx.controller.showPanel()
    let textView = try #require(findVoiceInputTextView(in: ctx.controller))
    textView.insertText("原稿", replacementRange: textView.selectedRange())

    await ctx.controller.confirm()?.value

    #expect(textView.isEditable)
    #expect(ctx.appState.inputText == "原稿")
    #expect(ctx.appState.errorMessage != nil)
    #expect(ctx.paster.pastedTexts.isEmpty)
    #expect(engine.startCallCount == (voiceEnabled ? 2 : 0))
    #expect(engine.state == (voiceEnabled ? .listening : .idle))
    #expect(ducker.restoreCallCount == 0)
    #expect(ducker.duckCallCount == (voiceEnabled ? 1 : 0))
    if voiceEnabled {
      engine.emitFinal("続き")
      #expect(ctx.appState.inputText == "原稿続き")
    }
  }

  @Test func retryKeepsRestoredInputAfterAnAutoScriptFailure() async throws {
    let ctx = makeController()
    let copy = Script(name: "Copy", scriptPath: "cat")
    let failure = Script(name: "Failure", scriptPath: "exit 7")
    ctx.appState.settings.script.scripts = [copy, failure]
    ctx.appState.settings.script.autoRunScriptId = copy.id
    ctx.appState.settings.voiceInput.isVoiceInputEnabled = false
    ctx.appState.settings.replacement.isAutoReplacementEnabled = true
    ctx.appState.settings.replacement.addReplacementRule(
      ReplacementRule(pattern: "draft", replacement: "draft!"))
    ctx.paster.errorToThrow = ClipboardPasterError.failedToCreateCGEvent
    ctx.controller.showPanel()
    ctx.appState.setInputText("draft")

    await ctx.controller.confirm()?.value
    #expect(ctx.appState.inputText == "draft!")
    #expect(ctx.paster.pastedTexts.isEmpty)

    ctx.paster.errorToThrow = nil
    ctx.appState.settings.script.autoRunScriptId = failure.id
    await ctx.controller.confirm()?.value
    #expect(ctx.appState.isInputPanelVisible)
    #expect(ctx.appState.inputText == "draft!")
    #expect(ctx.paster.pastedTexts.isEmpty)

    ctx.appState.settings.script.autoRunScriptId = copy.id
    await ctx.controller.confirm()?.value
    #expect(ctx.paster.pastedTexts == ["draft!"])
  }

  @Test(arguments: [false, true])
  func firstAutoScriptFailureReusesInputUntilEdited(editsBeforeSuccess: Bool) async throws {
    let inputs = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: inputs) }
    let failure = Script(
      name: "Failure",
      scriptPath: """
        cat >> '\(inputs.path)'
        printf '\\n' >> '\(inputs.path)'
        exit 7
        """)
    let copy = Script(name: "Copy", scriptPath: "cat")
    let ctx = makeController()
    ctx.appState.settings.script.scripts = [failure, copy]
    ctx.appState.settings.script.autoRunScriptId = failure.id
    ctx.appState.settings.voiceInput.isVoiceInputEnabled = false
    ctx.appState.settings.replacement.isAutoReplacementEnabled = true
    ctx.appState.settings.replacement.addReplacementRule(
      ReplacementRule(pattern: "draft", replacement: "draft!"))
    ctx.controller.showPanel()
    await Task.yield()
    let textView = try #require(findVoiceInputTextView(in: ctx.controller))
    textView.replaceText("  draft\n")
    ctx.appState.setInputText("  draft\n")

    for expectedInputs in ["draft!\n", "draft!\ndraft!\n"] {
      let confirmation = try #require(ctx.controller.confirm())
      await confirmation.value

      #expect(try String(contentsOf: inputs, encoding: .utf8) == expectedInputs)
      #expect(ctx.appState.isInputPanelVisible)
      #expect(ctx.appState.inputText == "draft!")
      #expect(textView.string == "draft!")
      #expect(textView.isEditable)
      #expect(ctx.appState.errorMessage != nil)
      #expect(ctx.paster.pastedTexts.isEmpty)
      #expect(ctx.historyStore.entries.isEmpty)
    }

    if editsBeforeSuccess {
      ctx.appState.settings.replacement.isAutoReplacementEnabled = false
      textView.insertText("?", replacementRange: NSRange(location: 6, length: 0))
      ctx.appState.settings.replacement.isAutoReplacementEnabled = true
      #expect(textView.string == "draft!?")
    }
    ctx.appState.settings.script.autoRunScriptId = copy.id
    let retry = try #require(ctx.controller.confirm())
    await retry.value

    let expected = editsBeforeSuccess ? "draft!!?" : "draft!"
    #expect(ctx.paster.pastedTexts == [expected])
    #expect(ctx.historyStore.entries.map(\.text) == [expected])
  }

  enum ManualRetry: CaseIterable {
    case failure, unchanged, changed
  }

  @Test(arguments: ManualRetry.allCases)
  func retryUsesManualOutputOrRestoredInputWhenManualScriptFails(
    manualRetry: ManualRetry
  ) async throws {
    let reader = MockSelectedTextReader()
    reader.resultToReturn = SelectedTextResult(text: "draft")
    let ctx = makeController(selectedTextReader: reader)
    let shortcut = ShortcutKey(modifiers: [.control], character: "s")!
    let command = switch manualRetry {
    case .failure: "exit 7"
    case .unchanged: "cat"
    case .changed: "printf ' draft!changed\\n'"
    }
    let manual = Script(name: "Manual", scriptPath: command, shortcutKey: shortcut)
    let auto = Script(name: "Copy", scriptPath: "cat")
    ctx.appState.settings.script.scripts = [manual, auto]
    ctx.appState.settings.script.autoRunScriptId = auto.id
    ctx.appState.settings.voiceInput.isVoiceInputEnabled = false
    ctx.appState.settings.replacement.isAutoReplacementEnabled = true
    ctx.appState.settings.replacement.addReplacementRule(
      ReplacementRule(pattern: "draft", replacement: "draft!"))
    ctx.paster.errorToThrow = ClipboardPasterError.failedToCreateCGEvent
    ctx.controller.showPanel()
    await Task.yield()
    let textView = try #require(findVoiceInputTextView(in: ctx.controller))

    let confirm = try #require(ctx.controller.confirm())
    await confirm.value
    try #require(textView.finalizedString == "draft!")
    #expect(ctx.paster.pastedTexts.isEmpty)

    try #require(ctx.controller.panel.onShortcutKey?(shortcut) == true)
    let manualRun = try #require(ctx.controller.shortcutScriptTask)
    await manualRun.value
    let expected = manualRetry == .changed ? " draft!changed\n" : "draft!"
    #expect(textView.finalizedString == expected)
    #expect((ctx.appState.errorMessage != nil) == (manualRetry == .failure))

    ctx.paster.errorToThrow = nil
    let retry = try #require(ctx.controller.confirm())
    await retry.value
    #expect(ctx.paster.pastedTexts == [expected])
    #expect(ctx.historyStore.entries.map(\.text) == [expected])
  }

  @Test(arguments: [true, false])
  func pasteFailureRunsReplacementAfterEditingOrOpeningANewRound(editsInPlace: Bool) async throws {
    let reader = MockSelectedTextReader()
    let ctx = makeController(selectedTextReader: reader)
    let script = Script(name: "Copy", scriptPath: "cat")
    ctx.appState.settings.script.scripts = [script]
    ctx.appState.settings.script.autoRunScriptId = script.id
    ctx.appState.settings.voiceInput.isVoiceInputEnabled = false
    ctx.appState.settings.replacement.isAutoReplacementEnabled = true
    ctx.appState.settings.replacement.addReplacementRule(
      ReplacementRule(pattern: "draft", replacement: "draft!"))
    ctx.controller.showPanel()
    await Task.yield()
    let textView = try #require(findVoiceInputTextView(in: ctx.controller))
    textView.replaceText("draft")
    ctx.appState.setInputText("draft")
    ctx.paster.errorToThrow = ClipboardPasterError.failedToCreateCGEvent
    await ctx.controller.confirm()?.value
    #expect(textView.string == "draft!")

    if editsInPlace {
      ctx.appState.settings.replacement.isAutoReplacementEnabled = false
      textView.insertText("?", replacementRange: NSRange(location: 6, length: 0))
      #expect(textView.string == "draft!?")
      textView.insertText("", replacementRange: NSRange(location: 6, length: 1))
      ctx.appState.settings.replacement.isAutoReplacementEnabled = true
    } else {
      ctx.controller.cancel()
      reader.resultToReturn = SelectedTextResult(text: "draft!")
      ctx.controller.showPanel()
      await Task.yield()
    }
    #expect(textView.string == "draft!")

    ctx.paster.errorToThrow = nil
    await ctx.controller.confirm()?.value

    #expect(ctx.paster.pastedTexts == ["draft!!"])
    #expect(ctx.historyStore.entries.map(\.text) == ["draft!!"])
  }

  @Test(arguments: [ClipboardPasterError.accessibilityNotTrusted, .targetAppTerminated], [true, false])
  func pasteFailureRefocusesTheEditorAndRestartsVoiceInput(
    error: ClipboardPasterError, voiceEnabled: Bool
  ) async throws {
    let paster = MockPaster()
    paster.errorToThrow = error
    let engine = MockVoiceInputEngine()
    let ducker = MockVolumeDucker()
    let ctx = makeController(paster: paster, makeEngine: { engine }, ducker: ducker)

    let hostingView = try #require(ctx.controller.panel.contentView)
    let contentView = NSView(frame: hostingView.frame)
    let focusSink = NSTextView(frame: .zero)
    // NSHostingView only supports SwiftUI-managed subviews, so use a shared parent.
    ctx.controller.panel.contentView = contentView
    hostingView.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(hostingView)
    contentView.addSubview(focusSink)
    NSLayoutConstraint.activate([
      hostingView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
      hostingView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
      hostingView.topAnchor.constraint(equalTo: contentView.topAnchor),
      hostingView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
    ])

    ctx.appState.settings.voiceInput.isVoiceInputEnabled = voiceEnabled
    ctx.controller.showPanel()
    await Task.yield()
    let textView = try #require(findVoiceInputTextView(in: ctx.controller), "textView not found")
    let startCallCountBeforeFailure = engine.startCallCount
    let stopCallCountBeforeFailure = engine.stopCallCount
    let cancelCallCountBeforeFailure = engine.cancelCallCount
    let text = "こんにちは"
    ctx.appState.setInputText(text)
    // orderOut does not clear NSWindow.firstResponder in this test host, so
    // model the focus transfer that occurs while the target app is activated.
    paster.onPasteAttempt = {
      ctx.controller.panel.initialFirstResponder = focusSink
      ctx.controller.panel.makeFirstResponder(nil)
      #expect(ctx.controller.panel.firstResponder !== textView)
    }

    await ctx.controller.confirm()?.value
    await Task.yield()

    #expect(ctx.appState.inputText == text)
    #expect(textView.string == text)
    expectVisibleWithoutTakingFocus(ctx.controller.panel)
    #expect(ctx.controller.panel.firstResponder === textView)
    #expect(textView.selectedRange() == NSRange(location: (text as NSString).length, length: 0))
    #expect(engine.startCallCount == startCallCountBeforeFailure + (voiceEnabled ? 1 : 0))
    #expect(engine.stopCallCount == stopCallCountBeforeFailure + 1)
    #expect(engine.cancelCallCount == cancelCallCountBeforeFailure)
    #expect(engine.state == (voiceEnabled ? .listening : .idle))
    #expect(ducker.restoreCallCount == 1)
    #expect(ducker.duckCallCount == (voiceEnabled ? 2 : 0))

    if voiceEnabled {
      engine.emitFinal("続き")
      #expect(ctx.appState.inputText == "こんにちは続き")
    }
  }

  @Test(arguments: [true, false])
  func confirmCommitsMarkedJapaneseTextBeforeStoppingVoiceInput(isAutomatic: Bool) async throws {
    let paster = MockPaster()
    let ctx = makeController(paster: paster)

    ctx.controller.showPanel()
    await Task.yield()
    let textView = try #require(findVoiceInputTextView(in: ctx.controller), "textView not found")
    ctx.appState.settings.replacement.isAutoReplacementEnabled = isAutomatic
    ctx.appState.settings.replacement.addReplacementRule(
      ReplacementRule(pattern: "こんにちは", replacement: "こんばんは"))
    textView.setMarkedText(
      "こんにちは",
      selectedRange: NSRange(location: 5, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0)
    )
    #expect(textView.hasMarkedText())

    await ctx.controller.confirm()?.value

    #expect(paster.pastedTexts == [isAutomatic ? "こんばんは" : "こんにちは"])
  }

  @Test func confirmWithEmptyTextActsAsCancel() async {
    let ducker = MockVolumeDucker()
    let ctx = makeController(ducker: ducker)

    ctx.controller.showPanel()
    ctx.appState.retainLastContent("hello")
    ctx.appState.setInputText("   \n  ")

    await ctx.controller.confirm()?.value

    #expect(ctx.appState.isInputPanelVisible == false)
    #expect(ctx.appState.inputText == "")
    #expect(ctx.paster.restoreClipboardCallCount == 1)
    #expect(ctx.historyStore.entries.isEmpty)
    #expect(ctx.appState.lastContent == "hello")
    #expect(ducker.restoreCallCount == 1)
  }

  @Test func confirmWhenNotVisibleIsNoop() async {
    let paster = MockPaster()
    let ctx = makeController(paster: paster)
    ctx.appState.setInputText("retained")

    await ctx.controller.confirm()?.value

    #expect(paster.pastedTexts.isEmpty)
    #expect(ctx.appState.inputText == "retained")
    #expect(paster.restoreClipboardCallCount == 0)
  }

  @Test(arguments: [true, false])
  func confirmWithoutTargetPreservesEditableTextAndAllowsRetry(noExternalActivation: Bool) async throws {
    let foreground = MockForegroundApplications()
    let ctx = makeController(foreground: foreground)
    ctx.appState.settings.voiceInput.isVoiceInputEnabled = false
    if noExternalActivation { foreground.activate(.current) }
    ctx.controller.showPanel()
    await Task.yield()
    let view = try #require(findVoiceInputTextView(in: ctx.controller))
    view.insertText("hello", replacementRange: NSRange(location: 0, length: 0))
    ctx.appState.offerScriptUndo(restoring: "before")
    if !noExternalActivation { foreground.frontmostApplication = nil }

    await ctx.controller.confirm()?.value

    #expect(ctx.appState.errorMessage == String(localized: "No paste target application"))
    #expect(ctx.appState.isInputPanelVisible)
    #expect(view.isEditable)
    #expect(view.string == "hello")
    #expect(ctx.appState.inputText == "hello")
    #expect(ctx.appState.scriptUndoText == "before")
    #expect(ctx.paster.pastedApplications.isEmpty)
    #expect(ctx.historyStore.entries.isEmpty)

    view.insertText("!", replacementRange: NSRange(location: 5, length: 0))
    foreground.activate(foreground.applicationB)
    foreground.activate(.current)
    await ctx.controller.confirm()?.value

    #expect(ctx.paster.pastedTexts == ["hello!"])
    #expect(ctx.paster.pastedApplications.first === foreground.applicationB)
  }

  @Test func cancelDuringConfirmIsIgnored() async throws {
    let paster = MockPaster()
    let ctx = makeController(paster: paster)

    ctx.controller.showPanel()
    ctx.appState.setInputText("hello")

    paster.suspendsPaste = true

    let confirmTask = try #require(ctx.controller.confirm())
    await paster.waitForPasteStart()
    ctx.foreground.activate(ctx.foreground.applicationB)

    ctx.controller.cancel()
    #expect(paster.restoreClipboardCallCount == 0)

    paster.finishPaste()
    await confirmTask.value

    #expect(ctx.appState.isInputPanelVisible == false)
    #expect(ctx.appState.inputText == "")
    #expect(paster.pastedTexts == ["hello"])
    #expect(paster.pastedApplications.first === ctx.foreground.applicationA)
    #expect(paster.pastedApplications.count == 1)
    #expect(ctx.appState.lastContent == "hello")
  }

  @Test func cancelCallsRestoreClipboard() {
    let paster = MockPaster()
    let ctx = makeController(paster: paster)

    ctx.controller.showPanel()
    ctx.controller.cancel()

    #expect(paster.restoreClipboardCallCount == 1)
  }

  @Test func confirmDoesNotRecordWhenDisabled() async {
    let paster = MockPaster()
    let ctx = makeController(paster: paster)

    ctx.appState.settings.history.isHistoryEnabled = false

    ctx.controller.showPanel()
    ctx.appState.setInputText("hello")

    await ctx.controller.confirm()?.value

    #expect(ctx.historyStore.entries.isEmpty)
    #expect(ctx.appState.lastContent == "hello")
  }

  @Test func confirmDoesNotRecordOnPasteFailure() async {
    let paster = MockPaster()
    paster.errorToThrow = ClipboardPasterError.accessibilityNotTrusted
    let ctx = makeController(paster: paster)

    ctx.controller.showPanel()
    ctx.appState.setInputText("hello")
    ctx.appState.offerScriptUndo(restoring: "before")

    await ctx.controller.confirm()?.value

    #expect(ctx.historyStore.entries.isEmpty)
    #expect(ctx.appState.lastContent == "hello")
    #expect(ctx.appState.scriptUndoText == nil)
  }
}

extension InputPanelControllerTests {
  enum FailedOperation: CaseIterable {
    case paste, automaticScript, manualScript
  }

  @Test(arguments: FailedOperation.allCases, [false, true])
  func operationFailureTakesPriorityOverVoiceError(
    operation: FailedOperation, recovers: Bool
  ) async throws {
    let engine = MockRestartableVoiceInputEngine()
    let ctx = makeController(makeEngine: { engine })
    let shortcut = try #require(ShortcutKey(modifiers: [.control], character: "s"))
    let failure = Script(name: "Failing script", scriptPath: "exit 7", shortcutKey: shortcut)
    ctx.appState.settings.script.scripts = [failure]
    ctx.appState.settings.script.autoRunScriptId = operation == .automaticScript ? failure.id : nil
    ctx.paster.errorToThrow = ClipboardPasterError.targetAppTerminated
    ctx.controller.showPanel()
    let view = try #require(findVoiceInputTextView(in: ctx.controller))
    view.insertText("draft", replacementRange: view.selectedRange())
    await ctx.controller.voiceCoordinator.restartTranscriberTask?.value

    engine.startError = .microphoneAccessDenied
    engine.restartPreparationError = recovers ? nil : .microphoneAccessDenied
    switch operation {
    case .paste, .automaticScript:
      await (try #require(ctx.controller.confirm())).value
      await Task.yield()
    case .manualScript:
      try #require(ctx.controller.panel.onShortcutKey?(shortcut) == true)
      await (try #require(ctx.controller.shortcutScriptTask)).value
    }
    #expect(engine.state == .error(.microphoneAccessDenied))
    let message = try #require(ctx.appState.errorMessage)
    switch operation {
    case .paste:
      #expect(message == String(localized: "Paste target application has been terminated."))
    case .automaticScript, .manualScript:
      #expect(message.contains(failure.name))
    }

    if recovers {
      let position = view.selectedRange().location == 0 ? view.string.utf16.count : 0
      view.setSelectedRange(NSRange(location: position, length: 0))
      await ctx.controller.voiceCoordinator.restartTranscriberTask?.value
      #expect(engine.state == .listening)
      #expect(ctx.appState.errorMessage == message)
    }
    view.insertText(" edited", replacementRange: view.selectedRange())
    await ctx.controller.voiceCoordinator.restartTranscriberTask?.value
    let voiceError = String(
      localized: "Microphone access denied. Open System Settings > Privacy & Security > Microphone."
    )
    #expect(ctx.appState.errorMessage == (recovers ? nil : voiceError))
  }
}

extension InputPanelControllerTests {
  @Test(arguments: [nil, " draft", " corrected", ""] as [String?])
  func autoScriptFailurePreservesPromptPreview(finalWhileStopping: String?) async throws {
    let (ctx, engine, view, shortcut) = try await makePromptRestartContext()
    let failure = Script(name: "Failing script", scriptPath: "exit 7")
    ctx.appState.settings.script.scripts.append(failure)
    ctx.appState.settings.script.autoRunScriptId = failure.id
    try await openPrompt(in: ctx, shortcut: shortcut)
    let prompt = try #require(ctx.appState.promptScript)
    let panel = ctx.controller.panel
    let focused = try await waitForCondition(timeout: .seconds(2)) {
      panel.contentView?.layoutSubtreeIfNeeded()
      return (panel.firstResponder as? NSTextView)?.isFieldEditor == true
    }
    try #require(focused)
    let editor = try #require(panel.firstResponder as? NSTextView)
    editor.insertText("typed", replacementRange: editor.selectedRange())
    let typed = try await waitForCondition(timeout: .seconds(2)) {
      ctx.appState.promptText == "typed"
    }
    try #require(typed)

    engine.delegate?.voiceInput(didUpdateVolatile: " draft")
    try #require(ctx.appState.volatilePromptText == " draft")
    if let finalWhileStopping {
      engine.onStop = { [weak engine, appState = ctx.appState] in
        engine?.delegate?.voiceInput(didFinalize: finalWhileStopping)
        #expect(appState.promptText + appState.volatilePromptText == "typed draft")
      }
    }

    await (try #require(ctx.controller.confirm())).value
    #expect(ctx.appState.promptScript == prompt)
    #expect(ctx.appState.errorMessage?.contains(failure.name) == true)
    #expect(engine.state == .listening)
    let expectedPrompt = "typed" + (finalWhileStopping ?? " draft")
    #expect(ctx.appState.promptText == expectedPrompt)
    #expect(ctx.appState.volatilePromptText.isEmpty)

    engine.delegate?.voiceInput(didUpdateVolatile: " next")
    #expect(ctx.appState.promptText + ctx.appState.volatilePromptText == expectedPrompt + " next")
    engine.delegate?.voiceInput(didFinalize: " next")
    #expect(ctx.appState.promptText == expectedPrompt + " next")
    #expect(ctx.appState.volatilePromptText.isEmpty)
    #expect(view.string == "before|after")
  }

  @Test(arguments: [nil, " corrected", ""] as [String?])
  func autoScriptFailureKeepsPromptSpeechOnceWhenRecognitionMovesOn(finalOfPreview: String?) async throws {
    let (ctx, engine, _, shortcut) = try await makePromptRestartContext()
    let failure = Script(name: "Failing script", scriptPath: "exit 7")
    ctx.appState.settings.script.scripts.append(failure)
    ctx.appState.settings.script.autoRunScriptId = failure.id
    try await openPrompt(in: ctx, shortcut: shortcut)
    ctx.appState.promptText = "typed"
    engine.delegate?.voiceInput(didUpdateVolatile: " draft")
    engine.onStop = { [weak engine] in
      if let finalOfPreview { engine?.delegate?.voiceInput(didFinalize: finalOfPreview) }
      engine?.delegate?.voiceInputDidAdvancePastPreview()
      engine?.delegate?.voiceInput(didFinalize: " next")
    }

    await (try #require(ctx.controller.confirm())).value

    #expect(ctx.appState.promptText == "typed" + (finalOfPreview ?? " draft") + " next")
    #expect(ctx.appState.volatilePromptText.isEmpty)
  }

  @Test(arguments: [true, false])
  func autoScriptFailureKeepsSpeechInOpenPrompt(voiceOn: Bool) async throws {
    let (ctx, engine, view, shortcut) = try await makePromptRestartContext(voiceOn: voiceOn)
    let failure = Script(name: "Failing script", scriptPath: "exit 7")
    ctx.appState.settings.script.scripts.append(failure)
    ctx.appState.settings.script.autoRunScriptId = failure.id
    try await openPrompt(in: ctx, shortcut: shortcut)
    let prompt = try #require(ctx.appState.promptScript)
    ctx.appState.promptText = "typed"

    await (try #require(ctx.controller.confirm())).value
    #expect(ctx.appState.promptScript == prompt)
    #expect(ctx.appState.promptText == "typed")
    #expect(ctx.appState.errorMessage?.contains(failure.name) == true)
    if !voiceOn { await ctx.controller.toggleVoiceInput() }
    #expect(engine.state == .listening)

    engine.delegate?.voiceInput(didUpdateVolatile: " draft")
    #expect(ctx.appState.volatilePromptText == " draft")
    #expect(view.string == "before|after")
    engine.delegate?.voiceInput(didFinalize: " spoken")
    #expect(ctx.appState.promptText == "typed spoken")
    #expect(ctx.appState.inputText == "before|after")

    ctx.controller.cancelPrompt()
    await ctx.controller.voiceCoordinator.restartTranscriberTask?.value
    engine.delegate?.voiceInput(didFinalize: " body")
    #expect(ctx.appState.promptScript == nil)
    #expect(ctx.appState.inputText == "before|after body")
  }
}

extension InputPanelControllerTests {
  struct SpeechDuringManualStop: CustomTestStringConvertible {
    var final: String?
    var movesOn: Bool
    var kept: String { (final ?? " draft") + (movesOn ? " next" : "") }
    var testDescription: String { "final \(final ?? "none"), moves on \(movesOn)" }

    @MainActor
    func deliver(to engine: MockRestartableVoiceInputEngine?) {
      if let final { engine?.delegate?.voiceInput(didFinalize: final) }
      guard movesOn else { return }
      engine?.delegate?.voiceInputDidAdvancePastPreview()
      engine?.delegate?.voiceInput(didFinalize: " next")
    }

    static let all = [nil, " corrected", ""].flatMap { final in
      [false, true].map { SpeechDuringManualStop(final: final, movesOn: $0) }
    }
  }

  @Test(arguments: SpeechDuringManualStop.all, [true, false])
  func manualScriptReceivesBodySpeechFinishedWhileStopping(
    speech: SpeechDuringManualStop, succeeds: Bool
  ) async throws {
    let (ctx, engine, view, shortcut) = try await makePromptRestartContext()
    ctx.appState.settings.script.scripts = [
      Script(name: "Manual", scriptPath: succeeds ? "tr a-z A-Z" : "exit 7", shortcutKey: shortcut)
    ]
    engine.delegate?.voiceInput(didUpdateVolatile: " draft")
    engine.onStop = { [weak engine] in speech.deliver(to: engine) }

    try #require(ctx.controller.panel.onShortcutKey?(shortcut) == true)
    await ctx.controller.shortcutScriptTask?.value

    let input = "before|" + speech.kept + "after"
    #expect(view.string == (succeeds ? input.uppercased() : input))
    #expect(ctx.appState.inputText == view.string)
    #expect(ctx.appState.scriptUndoText == (succeeds ? input : nil))
    #expect(engine.state == .listening)
  }

  @Test(arguments: [true, false], [true, false])
  func manualScriptReceivesAutoReplacedBodySpeech(
    autoReplacement: Bool, finalizesBeforeExecution: Bool
  ) async throws {
    let (ctx, engine, view, shortcut) = try await makePromptRestartContext()
    ctx.appState.settings.replacement.isAutoReplacementEnabled = autoReplacement
    ctx.appState.settings.replacement.addReplacementRule(
      ReplacementRule(pattern: "クロード", replacement: "Claude"))
    ctx.appState.settings.replacement.addReplacementRule(
      ReplacementRule(pattern: "Claude", replacement: "Claude!"))
    ctx.appState.settings.script.scripts = [
      Script(
        name: "Selection",
        scriptPath: "cat; printf '[%s:%s-%s]' \"$KOECHO_SELECTION\" \"$KOECHO_SELECTION_START\" \"$KOECHO_SELECTION_END\"",
        shortcutKey: shortcut)
    ]
    view.setSelectedRange(NSRange(location: "before|".utf16.count, length: "after".utf16.count))
    await ctx.controller.voiceCoordinator.restartTranscriberTask?.value
    engine.delegate?.voiceInput(didUpdateVolatile: "クロード ")
    try #require(view.volatileRange != nil)
    if finalizesBeforeExecution {
      engine.delegate?.voiceInput(didFinalize: "クロード ")
      try #require(view.volatileRange == nil)
      view.setSelectedRange(NSRange(location: view.string.utf16.count - "after".utf16.count, length: "after".utf16.count))
    }

    try #require(ctx.controller.panel.onShortcutKey?(shortcut) == true)
    await ctx.controller.shortcutScriptTask?.value

    let expected = autoReplacement ? "before|Claude! after[after:15-20]" : "before|クロード after[after:12-17]"
    #expect(view.string == expected)
  }

  @Test(arguments: SpeechDuringManualStop.all)
  func failedManualScriptKeepsPromptWithSpeechFinishedWhileStopping(speech: SpeechDuringManualStop) async throws {
    let (ctx, engine, view, shortcut) = try await makePromptRestartContext()
    ctx.appState.settings.script.scripts = [
      Script(
        name: "Prompt",
        scriptPath: "case \"$KOECHO_PROMPT\" in *retry) printf '%s' \"$KOECHO_PROMPT\";; *) printf '<%s>' \"$KOECHO_PROMPT\" >&2; exit 7;; esac",
        shortcutKey: shortcut, requiresPrompt: true)
    ]
    try await openPrompt(in: ctx, shortcut: shortcut)
    let prompt = try #require(ctx.appState.promptScript)
    let panel = ctx.controller.panel
    func promptFieldText() -> String? {
      panel.contentView?.layoutSubtreeIfNeeded()
      guard let editor = panel.firstResponder as? NSTextView, editor.isFieldEditor else { return nil }
      return editor.string
    }
    try #require(try await waitForCondition(timeout: .seconds(2)) { promptFieldText() != nil })
    ctx.appState.promptText = "typed"
    engine.delegate?.voiceInput(didUpdateVolatile: " draft")
    engine.onStop = { [weak engine] in speech.deliver(to: engine) }

    try #require(ctx.controller.panel.onShortcutKey?(shortcut) == true)
    await ctx.controller.shortcutScriptTask?.value

    let kept = "typed" + speech.kept
    #expect(ctx.appState.promptScript == prompt)
    #expect(ctx.appState.promptText == kept)
    #expect(ctx.appState.volatilePromptText.isEmpty)
    #expect(ctx.appState.errorMessage?.contains("<\(kept)>") == true)
    #expect(view.string == "before|after")
    #expect(try await waitForCondition(timeout: .seconds(2)) { promptFieldText() == kept })

    engine.onStop = nil
    engine.delegate?.voiceInput(didFinalize: " retry")
    try #require(ctx.controller.panel.onShortcutKey?(shortcut) == true)
    await ctx.controller.shortcutScriptTask?.value

    #expect(view.string == kept + " retry")
    #expect(ctx.appState.promptScript == nil)
    #expect(ctx.appState.promptText.isEmpty)
    #expect(ctx.appState.errorMessage == nil)
  }

  @Test func failedManualScriptKeepsPromptWithoutVoiceUntilEscape() async throws {
    let (ctx, engine, view, shortcut) = try await makePromptRestartContext(voiceOn: false)
    ctx.appState.settings.script.scripts = [
      Script(name: "Prompt", scriptPath: "exit 7", shortcutKey: shortcut, requiresPrompt: true)
    ]
    try await openPrompt(in: ctx, shortcut: shortcut)
    ctx.appState.promptText = "typed"

    try #require(ctx.controller.panel.onShortcutKey?(shortcut) == true)
    await ctx.controller.shortcutScriptTask?.value
    #expect(ctx.appState.promptScript != nil)
    #expect(ctx.appState.promptText == "typed")
    #expect(engine.state != .listening)

    ctx.controller.panel.onEscape?()
    #expect(ctx.appState.promptScript == nil)
    #expect(ctx.appState.promptText.isEmpty)
    #expect(ctx.appState.isInputPanelVisible)
    #expect(view.string == "before|after")
  }

  @Test func manualScriptSelectionMatchesBodyAfterSpeechFinishesWhileStopping() async throws {
    let (ctx, engine, view, shortcut) = try await makePromptRestartContext()
    ctx.appState.settings.script.scripts = [
      Script(
        name: "Selection",
        scriptPath: "cat; printf '[%s:%s-%s]' \"$KOECHO_SELECTION\" \"$KOECHO_SELECTION_START\" \"$KOECHO_SELECTION_END\"",
        shortcutKey: shortcut)
    ]
    view.setSelectedRange(NSRange(location: "before|".utf16.count, length: "after".utf16.count))
    engine.onStop = { [weak engine] in engine?.delegate?.voiceInput(didFinalize: "late ") }

    try #require(ctx.controller.panel.onShortcutKey?(shortcut) == true)
    await ctx.controller.shortcutScriptTask?.value

    #expect(view.string == "before|late after[after:12-17]")
  }

  @Test(arguments: [0, 3])
  func failedManualScriptRestoresSelectionAndSpeechPosition(selectionLength: Int) async throws {
    let (ctx, engine, view, shortcut) = try await makePromptRestartContext()
    ctx.appState.settings.script.scripts = [
      Script(name: "Failing", scriptPath: "exit 7", shortcutKey: shortcut)
    ]
    view.setSelectedRange(NSRange(location: "before|".utf16.count, length: selectionLength))
    engine.onStop = { [weak engine] in engine?.delegate?.voiceInput(didFinalize: "late ") }

    try #require(ctx.controller.panel.onShortcutKey?(shortcut) == true)
    await ctx.controller.shortcutScriptTask?.value

    #expect(view.string == "before|late after")
    #expect(
      view.selectedRange()
        == NSRange(location: "before|late ".utf16.count, length: selectionLength))
    engine.onStop = nil
    engine.delegate?.voiceInput(didFinalize: "again ")
    #expect(ctx.appState.inputText == "before|late again after")
  }

  @Test func cancellingManualStopDropsItsSpeechFromTheNextPanel() async throws {
    let (ctx, engine, view, shortcut) = try await makePromptRestartContext()
    ctx.appState.settings.script.scripts = [
      Script(
        name: "Prompt",
        scriptPath: """
          if [ "$KOECHO_PROMPT" = "next prompt" ]; then
            printf 'prompt matched'
          else
            printf 'unexpected prompt'
          fi
          """,
        shortcutKey: shortcut, requiresPrompt: true)
    ]
    let release = AsyncStream<Void>.makeStream()
    defer { release.continuation.finish() }
    engine.onStop = { [weak engine] in
      engine?.delegate?.voiceInput(didFinalize: " spoken")
      for await _ in release.stream { break }
    }
    try await openPrompt(in: ctx, shortcut: shortcut)
    try #require(ctx.controller.panel.onShortcutKey?(shortcut) == true)
    let manual = try #require(ctx.controller.shortcutScriptTask)
    try #require(try await waitForCondition(timeout: .seconds(2)) { engine.state == .stopping })

    ctx.controller.panel.onEscape?()
    ctx.controller.showPanel()
    release.continuation.finish()
    await manual.value

    #expect(ctx.appState.inputPanel.isEditing)
    #expect(ctx.appState.promptScript == nil)
    #expect(ctx.appState.promptText.isEmpty)
    #expect(view.string.isEmpty)

    engine.onStop = nil
    try await openPrompt(in: ctx, shortcut: shortcut)
    ctx.appState.promptText = "next prompt"
    try #require(ctx.controller.panel.onShortcutKey?(shortcut) == true)
    let nextManual = try #require(ctx.controller.shortcutScriptTask)
    await nextManual.value

    #expect(view.string == "prompt matched")
  }
}
