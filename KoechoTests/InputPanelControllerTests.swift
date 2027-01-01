import AppKit
import Foundation
import KoechoCore
import KoechoPlatform
import SwiftUI
import Testing

@testable import Koecho

@MainActor
@Suite(.failOnUnexpectedAppInput, .serialized)
struct InputPanelControllerTests {
  @Test func swiftUIRefreshPreservesActiveJapaneseComposition() throws {
    var editorUpdates = 0
    var editorTextView: VoiceInputTextView?
    var editor = VoiceInputTextEditor(
      text: "本文", isDisabled: false, replacementRules: [], isAutoReplacementEnabled: false,
      onRefreshReplacementCandidates: { editorUpdates += 1 }, onTextChanged: { _ in },
      onAddReplacementRule: { _ in }, onViewCreated: { editorTextView = $0 })
    let host = NSHostingView(rootView: editor)
    host.frame = NSRect(x: 0, y: 0, width: 320, height: 180)
    host.layoutSubtreeIfNeeded()
    let view = try #require(editorTextView)
    try #require(view.isEditable)
    view.setMarkedText(
      "かな", selectedRange: NSRange(location: 2, length: 0),
      replacementRange: NSRange(location: 2, length: 0))
    try #require(view.hasMarkedText())
    let updatesBeforeComposition = editorUpdates

    editor.isAutoReplacementEnabled = true
    host.rootView = editor
    host.layoutSubtreeIfNeeded()

    try #require(editorUpdates > updatesBeforeComposition)
    #expect(editorTextView === view)
    #expect(view.isEditable)
    #expect(view.hasMarkedText())
    #expect(view.string == "本文かな")
    view.setMarkedText(
      "仮名", selectedRange: NSRange(location: 2, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    view.unmarkText()
    #expect(view.string == "本文仮名")
  }

  @Test func swiftUIRefreshDuringJapaneseCommitPreservesAcceptedText() throws {
    var editorTextView: VoiceInputTextView?
    var editor = VoiceInputTextEditor(
      text: "", isDisabled: false, replacementRules: [], isAutoReplacementEnabled: false,
      onRefreshReplacementCandidates: {}, onTextChanged: { _ in },
      onAddReplacementRule: { _ in }, onViewCreated: { editorTextView = $0 })
    let host = NSHostingView(rootView: editor)
    host.frame = NSRect(x: 0, y: 0, width: 320, height: 180)
    host.layoutSubtreeIfNeeded()
    let view = try #require(editorTextView)
    view.setMarkedText(
      "アイ", selectedRange: NSRange(location: 0, length: 2),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    try #require(view.hasMarkedText())
    view.acceptsEdit = { _ in false }

    var refreshedDuringCommit = false
    view.onDisplayTextChanged = {
      guard !refreshedDuringCommit, !view.hasMarkedText() else { return }
      refreshedDuringCommit = true
      editor.isDisabled = true
      host.rootView = editor
      host.layoutSubtreeIfNeeded()
      #expect(view.isEditable)
    }
    defer { view.onDisplayTextChanged = nil }

    view.commitMarkedTextIfNeeded()

    #expect(refreshedDuringCommit)
    #expect(!view.hasMarkedText())
    #expect(view.string == "アイ")
    editor.text = "アイ"
    host.rootView = editor
    host.layoutSubtreeIfNeeded()
    #expect(!view.isEditable)
    #expect(view.string == "アイ")
  }

  @Test func minimumFrameRemainsReachableWithHostedContent() async throws {
    let ctx = makeController()
    let panel = ctx.controller.panel
    #expect(panel.frameAutosaveName.isEmpty)
    panel.setFrame(NSRect(x: 0, y: 0, width: 320, height: 180), display: false)
    ctx.controller.showPanel()
    await Task.yield()
    panel.contentView?.layoutSubtreeIfNeeded()

    #expect(panel.frame.size == NSSize(width: 320, height: 180))
    #expect(panel.contentView?.fittingSize == NSSize(width: 320, height: 180))
    let textView = try #require(findVoiceInputTextView(in: ctx.controller))
    let editorViewport = try #require(textView.enclosingScrollView)
    #expect(editorViewport.visibleRect.width > 0)
    #expect(editorViewport.visibleRect.height > 0)
    let savedFrame = NSRect(x: 120, y: 180, width: 460, height: 320)
    panel.setFrame(savedFrame, display: false)
    ctx.controller.cancel()
    ctx.controller.showPanel()
    ctx.appState.advanceInputPanel(.showPrompt(Script(
      name: "Prompt", scriptPath: "prompt.sh", requiresPrompt: true)))
    await Task.yield()
    panel.contentView?.layoutSubtreeIfNeeded()
    #expect(panel.frame == savedFrame)
    #expect(panel.contentView?.fittingSize == NSSize(width: 320, height: 180))
    ctx.controller.cancel()
  }

  @Test func showPanelSetsState() {
    let ctx = makeController()

    ctx.controller.showPanel()

    #expect(ctx.appState.isInputPanelVisible == true)
    #expect(ctx.appState.inputText == "")
    #expect(ctx.controller.panel.isVisible)
  }

  @Test func cancelClearsState() {
    let ctx = makeController()

    ctx.controller.showPanel()
    ctx.appState.setInputText("some text")
    ctx.controller.cancel()

    #expect(ctx.appState.isInputPanelVisible == false)
    #expect(ctx.appState.inputText == "")
    #expect(!ctx.controller.panel.isVisible)
  }

  @Test(arguments: [false, true])
  func closingPanelRetainsDisplayedMarkedAndVolatileContent(closeButton: Bool) async throws {
    let ctx = makeController()
    ctx.controller.showPanel()
    await Task.yield()
    let view = try #require(findVoiceInputTextView(in: ctx.controller))
    view.replaceText("  body")
    ctx.appState.setInputText("stale finalized text")
    view.setVolatileText(" voice", at: (view.string as NSString).length)
    view.setMarkedText(
      "変換中", selectedRange: NSRange(location: 3, length: 0),
      replacementRange: NSRange(location: (view.string as NSString).length, length: 0))
    let displayed = view.string
    #expect(displayed.contains(" voice"))
    #expect(displayed.contains("変換中"))
    let acceptsEdit = try #require(view.acceptsEdit)
    var refusedEditsWhileClosing = 0
    view.acceptsEdit = { action in
      let accepted = acceptsEdit(action)
      if case .edit = action, !accepted, view.isEditable, view.hasMarkedText() {
        refusedEditsWhileClosing += 1
        // Let AppKit unwind instead of overflowing if it keeps retrying the same marked range.
        return refusedEditsWhileClosing >= 3
      }
      return accepted
    }
    defer { view.acceptsEdit = acceptsEdit }
    if closeButton { ctx.controller.panel.close() } else { ctx.controller.panel.onEscape?() }
    ctx.controller.panel.contentView?.layoutSubtreeIfNeeded()
    #expect(refusedEditsWhileClosing == 0)
    #expect(!view.isEditable)
    #expect(!view.hasMarkedText())
    #expect(!ctx.appState.isInputPanelVisible)
    #expect(ctx.appState.lastContent == displayed)
    #expect(ctx.historyStore.entries.isEmpty)
    ctx.controller.showPanel()
    await Task.yield()
    #expect(view.isEditable)
    #expect(!view.hasMarkedText())
    #expect(view.string.isEmpty)
    #expect(ctx.appState.lastContent == displayed)
    ctx.appState.setInputText("stale state must not replace empty editor")
    view.replaceText("")
    ctx.controller.cancel()
    #expect(ctx.appState.lastContent == displayed)
  }

  @Test func showPanelTwicePreservesText() {
    let ctx = makeController()

    ctx.controller.showPanel()
    ctx.appState.setInputText("hello")
    ctx.controller.showPanel()
    expectVisibleWithoutTakingFocus(ctx.controller.panel)

    #expect(ctx.appState.inputText == "hello")
    #expect(ctx.appState.isInputPanelVisible == true)
  }

  @Test func cancelWhenNotVisibleIsNoop() {
    let ctx = makeController()
    ctx.appState.setInputText("retained")

    ctx.controller.cancel()

    #expect(ctx.appState.isInputPanelVisible == false)
    #expect(ctx.appState.inputText == "retained")
    #expect(ctx.paster.restoreClipboardCallCount == 0)
    #expect(ctx.appState.lastContent == nil)
  }

  @Test func showCancelShowCycle() {
    let ctx = makeController()

    ctx.controller.showPanel()
    #expect(ctx.appState.isInputPanelVisible == true)

    ctx.controller.cancel()
    #expect(ctx.appState.isInputPanelVisible == false)

    ctx.controller.showPanel()
    #expect(ctx.appState.isInputPanelVisible == true)
    #expect(ctx.appState.inputText == "")
    #expect(ctx.controller.panel.isVisible)
  }

  @Test(arguments: [false, true])
  func escapeDuringLanguageSwitchDiscardsLateStop(reopen: Bool) async throws {
    var engines: [MockVoiceInputEngine] = []
    let ctx = makeController(makeEngine: {
      let engine = MockVoiceInputEngine()
      engines.append(engine)
      return engine
    })
    ctx.appState.settings.voiceInput.speechAnalyzerLocale = "ja-JP"
    ctx.controller.showPanel()
    await Task.yield()
    let textView = try #require(findVoiceInputTextView(in: ctx.controller))
    let oldEngine = try #require(engines.last)
    #expect(oldEngine.state == .listening)
    let stopStarted = AsyncStream<Void>.makeStream()
    let finishStop = AsyncStream<Void>.makeStream()
    defer {
      finishStop.continuation.finish()
      stopStarted.continuation.finish()
      ctx.controller.cancel()
    }
    oldEngine.onStop = {
      stopStarted.continuation.yield(())
      for await _ in finishStop.stream { break }
    }
    let switchTask = Task { await ctx.controller.selectLanguage("en-US") }
    for await _ in stopStarted.stream { break }
    #expect(oldEngine.state == .stopping)
    ctx.controller.panel.onEscape?()
    #expect(!ctx.appState.isInputPanelVisible)
    #expect(!ctx.controller.panel.isVisible)
    #expect(oldEngine.cancelCallCount == 1)

    if reopen {
      ctx.controller.showPanel()
      await Task.yield()
      textView.replaceText("next session")
      ctx.appState.setInputText("next session")
      textView.setSelectedRange(NSRange(location: 2, length: 0))
      ctx.controller.voiceCoordinator.handleCursorMoved(2)
      textView.setVolatileText("draft", at: 2)
    }
    let expectedEngines = engines.count
    let currentEngine = try #require(engines.last)
    let expectedText = textView.string
    let expectedSelection = textView.selectedRange()
    let expectedVolatileRange = textView.volatileRange
    finishStop.continuation.yield(())
    await switchTask.value

    #expect(engines.count == expectedEngines)
    #expect(oldEngine.startCallCount == 1)
    #expect(ctx.appState.isInputPanelVisible == reopen)
    #expect(ctx.controller.panel.isVisible == reopen)
    if reopen {
      #expect(ctx.controller.voiceCoordinator.engine === currentEngine)
      #expect(currentEngine.state == .listening)
      #expect(textView.string == expectedText)
      #expect(textView.selectedRange() == expectedSelection)
      #expect(textView.volatileRange == expectedVolatileRange)
      #expect(ctx.appState.inputText == "next session")
      #expect(ctx.controller.voiceCoordinator.voiceInsertionPoint == 2)
      currentEngine.delegate?.voiceInput(didFinalize: "new")
      #expect(ctx.appState.inputText == "nenewxt session")
    } else {
      #expect(oldEngine.state == .idle)
      #expect(ctx.appState.inputText.isEmpty)
    }
  }

  @Test func languageSwitchStartsSelectedEngineAndNextShowUsesSelection() async throws {
    var appState: AppState?
    var engines: [MockVoiceInputEngine] = []
    var locales: [String?] = []
    let ctx = makeController(makeEngine: {
      let engine = MockVoiceInputEngine()
      engines.append(engine)
      locales.append(appState?.settings.voiceInput.speechAnalyzerLocale)
      return engine
    })
    appState = ctx.appState
    ctx.appState.settings.voiceInput.speechAnalyzerLocale = "ja-JP"
    ctx.controller.showPanel()
    await Task.yield()
    let oldEngine = try #require(engines.last)
    let stopStarted = AsyncStream<Void>.makeStream()
    let finishStop = AsyncStream<Void>.makeStream()
    defer {
      finishStop.continuation.finish()
      stopStarted.continuation.finish()
      ctx.controller.cancel()
    }
    oldEngine.onStop = {
      stopStarted.continuation.yield(())
      for await _ in finishStop.stream { break }
    }
    let countBeforeSwitch = engines.count
    let switchTask = Task { await ctx.controller.selectLanguage("en-US") }
    for await _ in stopStarted.stream { break }
    #expect(engines.count == countBeforeSwitch)
    finishStop.continuation.yield(())
    await switchTask.value
    let switchedEngine = try #require(engines.last)
    #expect(switchedEngine !== oldEngine)
    #expect(oldEngine.state == .idle)
    #expect(switchedEngine.state == .listening)
    #expect(locales.last == "en-US")

    ctx.controller.panel.onEscape?()
    ctx.controller.showPanel()
    await Task.yield()
    let nextEngine = try #require(engines.last)
    #expect(nextEngine !== switchedEngine)
    #expect(nextEngine.state == .listening)
    #expect(locales.last == "en-US")
  }

  @Test func showPanelWithSelectedTextSetsInputText() async throws {
    let mockReader = MockSelectedTextReader()
    mockReader.resultToReturn = SelectedTextResult(text: "selected text")
    let ctx = makeController(selectedTextReader: mockReader)

    ctx.controller.showPanel()

    await Task.yield()
    let textView = try #require(findVoiceInputTextView(in: ctx.controller))
    #expect(ctx.appState.inputText == "selected text")
    #expect(textView.string == "selected text")
  }

  @Test func confirmWithSelectedTextOnly() async {
    let mockReader = MockSelectedTextReader()
    mockReader.resultToReturn = SelectedTextResult(text: "selected text")
    let paster = MockPaster()
    let ctx = makeController(paster: paster, selectedTextReader: mockReader)

    ctx.controller.showPanel()

    await ctx.controller.confirm()?.value

    #expect(paster.pastedTexts == ["selected text"])
    #expect(ctx.appState.isInputPanelVisible == false)
  }

  @Test func microphoneStartAndCancellationReachDucker() async throws {
    let ducker = MockVolumeDucker()
    let ctx = makeController(ducker: ducker)
    ctx.controller.showPanel()
    let engine = try #require(ctx.controller.voiceCoordinator.engine as? MockVoiceInputEngine)

    await engine.delegate?.voiceInputWillStartCapture()
    #expect(ducker.captureWillStartCallCount == 1)
    engine.delegate?.voiceInputDidStartCapture()
    #expect(ducker.captureEvents == [true])
    ctx.controller.cancel()
    #expect(ducker.captureEvents == [true, false])
  }

  @Test func quittingClosesThePanelAndWaitsForTheVolume() async {
    let ducker = MockVolumeDucker()
    let ctx = makeController(ducker: ducker)
    ctx.controller.showPanel()
    await ctx.controller.finishBeforeQuit()
    #expect(!ctx.appState.isInputPanelVisible)
    #expect(ducker.restoreCallCount == 1)
    #expect(ducker.finishRestoringCallCount == 1)

    ctx.controller.showPanel()
    #expect(!ctx.appState.isInputPanelVisible)
    #expect(ducker.duckCallCount == 1)
  }

  @Test func cancelCallsRestore() {
    let ducker = MockVolumeDucker()
    let ctx = makeController(ducker: ducker)
    ctx.controller.showPanel()
    ctx.controller.cancel()
    #expect(ducker.restoreCallCount == 1)
  }

  @Test func showPanelTwiceDoesNotDoubleDuck() {
    let ducker = MockVolumeDucker()
    let ctx = makeController(ducker: ducker)
    ctx.controller.showPanel()
    #expect(ducker.duckCallCount == 1)
    ctx.controller.showPanel()
    #expect(ducker.duckCallCount == 1)
  }

  @Test(arguments: [true, false])
  func recognitionSettingsChangeTheOpenPanel(fromSettings: Bool) async throws {
    var voiceInput: VoiceInputSettings?
    var engines: [MockVoiceInputEngine] = []
    var locales: [String?] = []
    let ctx = makeController(makeEngine: {
      let engine = MockVoiceInputEngine()
      engines.append(engine)
      locales.append(voiceInput?.speechAnalyzerLocale)
      return engine
    })
    let settings = ctx.appState.settings.voiceInput
    voiceInput = settings
    settings.speechAnalyzerLocale = "ja-JP"
    settings.isVoiceInputEnabled = true
    let changeFinished = AsyncStream<Void>.makeStream()
    let section = VoiceInputSection(
      appState: ctx.appState,
      onChangeRecognition: { change in
        await ctx.controller.changeRecognition(change)
        changeFinished.continuation.yield(())
      },
      languages: testInputPanelLanguages()
    )
    var completions = changeFinished.stream.makeAsyncIterator()
    let finishStop = AsyncStream<Void>.makeStream()
    defer {
      finishStop.continuation.finish()
      changeFinished.continuation.finish()
      ctx.controller.cancel()
    }

    ctx.controller.showPanel()
    await Task.yield()
    let firstEngine = try #require(engines.last)
    let textView = try #require(findVoiceInputTextView(in: ctx.controller))
    try #require(firstEngine.state == .listening)
    textView.replaceText("", selecting: NSRange(location: 0, length: 0))
    ctx.appState.setInputText("")
    ctx.controller.voiceCoordinator.handleCursorMoved(0)
    firstEngine.delegate?.voiceInput(didUpdateVolatile: "draft")
    firstEngine.onStop = {
      for await _ in finishStop.stream { break }
    }

    let disableTask: Task<Void, Never>?
    if fromSettings {
      section.voiceInputEnabled.wrappedValue = false
      disableTask = nil
    } else {
      disableTask = Task.immediate { @MainActor in await ctx.controller.toggleVoiceInput() }
    }

    #expect(!section.voiceInputEnabled.wrappedValue)
    #expect(firstEngine.state == .stopping)
    #expect(textView.string == "draft")
    firstEngine.delegate?.voiceInput(didFinalize: "whole")
    #expect(textView.finalizedString == "whole")
    finishStop.continuation.finish()
    if let disableTask { await disableTask.value } else { _ = await completions.next() }
    #expect(firstEngine.state == .idle)
    #expect(firstEngine.stopCallCount == 1)
    firstEngine.delegate?.voiceInput(didUpdateVolatile: "late preview")
    firstEngine.delegate?.voiceInput(didFinalize: "late final")
    #expect(textView.string == "whole")
    #expect(ctx.appState.inputText == "whole")

    let engineCount = engines.count
    if fromSettings {
      section.speechAnalyzerLocale.wrappedValue = "en-US"
      _ = await completions.next()
    } else {
      await ctx.controller.selectLanguage("en-US")
    }
    #expect(section.speechAnalyzerLocale.wrappedValue == "en-US")
    #expect(engines.count == engineCount)
    #expect(firstEngine.state == .idle)

    if fromSettings {
      section.voiceInputEnabled.wrappedValue = true
      _ = await completions.next()
    } else {
      await ctx.controller.toggleVoiceInput()
    }
    #expect(section.voiceInputEnabled.wrappedValue)
    #expect(engines.count == engineCount + 1)
    let secondEngine = try #require(engines.last)
    #expect(secondEngine.state == .listening)
    #expect(locales.last == "en-US")
    secondEngine.delegate?.voiceInput(didFinalize: "resumed")
    #expect(ctx.appState.inputText.contains("resumed"))

    secondEngine.delegate?.voiceInput(didUpdateVolatile: "kept preview")
    let displayed = textView.string
    try #require(displayed.contains("kept preview"))
    if fromSettings {
      section.speechAnalyzerLocale.wrappedValue = "ja-JP"
      _ = await completions.next()
    } else {
      await ctx.controller.selectLanguage("ja-JP")
    }
    #expect(section.speechAnalyzerLocale.wrappedValue == "ja-JP")
    #expect(secondEngine.state == .idle)
    #expect(engines.count == engineCount + 2)
    let thirdEngine = try #require(engines.last)
    #expect(thirdEngine.state == .listening)
    #expect(locales.last == "ja-JP")
    secondEngine.delegate?.voiceInput(didFinalize: "late final")
    #expect(ctx.appState.inputText == displayed)
    thirdEngine.delegate?.voiceInput(didFinalize: "switched")
    #expect(ctx.appState.inputText.contains("switched"))
  }

  @Test func settingsLocaleSpellingCorrectionDoesNotRestartRecognition() async throws {
    let ctx = makeController()
    let settings = ctx.appState.settings.voiceInput
    settings.speechAnalyzerLocale = "en-US"
    let section = VoiceInputSection(
      appState: ctx.appState, onChangeRecognition: ctx.controller.changeRecognition,
      languages: testInputPanelLanguages()
    )
    defer { ctx.controller.cancel() }
    ctx.controller.showPanel()
    await Task.yield()
    let engine = try #require(ctx.controller.voiceCoordinator.engine as? MockVoiceInputEngine)
    try #require(engine.state == .listening)

    section.speechAnalyzerLocale.wrappedValue = "en_US"

    #expect(section.speechAnalyzerLocale.wrappedValue == "en_US")
    #expect(engine.stopCallCount == 0)
    #expect(engine.state == .listening)
  }

  @Test func showPanelWithVoiceOffSkipsDucking() {
    let ducker = MockVolumeDucker()
    let ctx = makeController(ducker: ducker)
    ctx.appState.settings.voiceInput.isVoiceInputEnabled = false
    ctx.controller.showPanel()

    #expect(ducker.duckCallCount == 0)
  }

  @Test func volumeFollowsVoiceButtonWhilePanelStaysOpen() async {
    let ducker = MockVolumeDucker()
    let ctx = makeController(ducker: ducker)
    ctx.appState.settings.voiceInput.isVoiceInputEnabled = false
    ctx.controller.showPanel()
    defer { ctx.controller.cancel() }

    #expect(ducker.duckCallCount == 0)
    await ctx.controller.toggleVoiceInput()
    #expect(ducker.duckCallCount == 1)
    await ctx.controller.toggleVoiceInput()
    #expect(ducker.restoreCallCount == 1)
    await ctx.controller.toggleVoiceInput()
    #expect(ducker.duckCallCount == 2)
    #expect(ctx.appState.isInputPanelVisible)
  }

  @Test(arguments: [false, true])
  func languageShortcutKeepsVoiceModeAndUsesSelectedEngine(voiceEnabled: Bool) async throws {
    let ducker = MockVolumeDucker()
    var appState: AppState?
    var engines: [MockVoiceInputEngine] = []
    var locales: [String?] = []
    let ctx = makeController(makeEngine: {
      let engine = MockVoiceInputEngine()
      engines.append(engine)
      locales.append(appState?.settings.voiceInput.speechAnalyzerLocale)
      return engine
    }, ducker: ducker, languages: testInputPanelLanguages(reserved: ["ja-JP", "en-US"]))
    appState = ctx.appState
    defer { ctx.controller.cancel() }
    let key = ShortcutKey(modifiers: [.control], character: "l")!
    ctx.appState.settings.voiceInput.nextLanguageShortcutKey = key
    ctx.appState.settings.voiceInput.isVoiceInputEnabled = voiceEnabled
    ctx.appState.settings.voiceInput.speechAnalyzerLocale = "ja-JP"
    #expect(ctx.controller.panel.onShortcutKey?(key) == false)
    ctx.controller.showPanel()
    await Task.yield()
    let oldEngine = try #require(engines.last)
    #expect(ctx.controller.panel.onShortcutKey?(key) == true)
    await ctx.controller.languageShortcutTask?.value
    #expect(ctx.appState.settings.voiceInput.speechAnalyzerLocale == "en-US")
    #expect(ctx.appState.settings.voiceInput.isVoiceInputEnabled == voiceEnabled)
    #expect(ducker.duckCallCount == (voiceEnabled ? 1 : 0))
    #expect(ducker.restoreCallCount == 0)
    if !voiceEnabled {
      #expect(engines.last === oldEngine)
      #expect(oldEngine.state == .idle)
      await ctx.controller.toggleVoiceInput()
    }
    #expect(locales.last == "en-US")
    #expect(engines.last?.state == .listening)
  }

  @Test func languageShortcutIgnoresUnassignedDifferentAndSingleLanguage() async {
    let ctx = makeController(languages: testInputPanelLanguages(reserved: ["en_US"]))
    defer { ctx.controller.cancel() }
    let key = ShortcutKey(modifiers: [.control], character: "l")!
    ctx.appState.settings.voiceInput.speechAnalyzerLocale = "en-US"
    ctx.controller.showPanel()
    #expect(ctx.controller.panel.onShortcutKey?(key) == false)
    ctx.appState.settings.voiceInput.nextLanguageShortcutKey = key
    #expect(ctx.controller.panel.onShortcutKey?(ShortcutKey(modifiers: [.option], character: "l")!) == false)
    let engine = ctx.controller.voiceCoordinator.engine
    #expect(ctx.controller.panel.onShortcutKey?(key) == true)
    await ctx.controller.languageShortcutTask?.value
    #expect(ctx.appState.settings.voiceInput.speechAnalyzerLocale == "en-US")
    #expect(ctx.controller.voiceCoordinator.engine === engine)
  }

  @Test func languageShortcutIsNotHandledDuringConfirmation() async {
    let engine = MockVoiceInputEngine()
    let ctx = makeController(makeEngine: { engine })
    let key = ShortcutKey(modifiers: [.control], character: "l")!
    ctx.appState.settings.voiceInput.nextLanguageShortcutKey = key
    ctx.appState.settings.voiceInput.speechAnalyzerLocale = "ja-JP"
    ctx.controller.showPanel()
    let stopStarted = AsyncStream<Void>.makeStream()
    let finishStop = AsyncStream<Void>.makeStream()
    engine.onStop = {
      stopStarted.continuation.yield(())
      for await _ in finishStop.stream { break }
    }
    let confirming = ctx.controller.confirm()
    for await _ in stopStarted.stream { break }
    #expect(ctx.controller.panel.onShortcutKey?(key) == false)
    #expect(ctx.appState.settings.voiceInput.speechAnalyzerLocale == "ja-JP")
    finishStop.continuation.yield(())
    await confirming?.value
    stopStarted.continuation.finish()
    finishStop.continuation.finish()
  }

  @Test func voiceShortcutTogglesOnlyInsidePanel() async {
    let ctx = makeController()
    let key = ShortcutKey(modifiers: [.control], character: "v")!
    #expect(ctx.appState.settings.voiceInput.voiceInputShortcutKey == key)
    #expect(ctx.controller.panel.onShortcutKey?(key) == false)

    ctx.controller.showPanel()
    #expect(ctx.controller.panel.onShortcutKey?(key) == true)
    await ctx.controller.voiceShortcutTask?.value
    #expect(!ctx.appState.settings.voiceInput.isVoiceInputEnabled)

    #expect(ctx.controller.panel.onShortcutKey?(key) == true)
    await ctx.controller.voiceShortcutTask?.value
    #expect(ctx.appState.settings.voiceInput.isVoiceInputEnabled)

    ctx.controller.cancel()
    #expect(ctx.controller.panel.onShortcutKey?(key) == false)
  }

  @Test func voiceShortcutDoesNotHandleUnassignedOrDifferentKey() {
    let ctx = makeController()
    let key = ShortcutKey(modifiers: [.control], character: "v")!
    ctx.appState.settings.voiceInput.voiceInputShortcutKey = nil
    ctx.controller.showPanel()
    #expect(ctx.controller.panel.onShortcutKey?(key) == false)
    ctx.appState.settings.voiceInput.voiceInputShortcutKey = key
    #expect(
      ctx.controller.panel.onShortcutKey?(ShortcutKey(modifiers: [.option], character: "v")!)
        == false)
  }

  @Test(arguments: [false, true])
  func enablingVoiceFromOffPreservesRecognitionLocale(usingShortcut: Bool) async {
    let ctx = makeController()
    let key = ShortcutKey(modifiers: [.control], character: "v")!
    ctx.appState.settings.voiceInput.isVoiceInputEnabled = false
    ctx.appState.settings.voiceInput.speechAnalyzerLocale = "ja-JP"
    ctx.appState.settings.voiceInput.voiceInputShortcutKey = key
    ctx.controller.showPanel()

    if usingShortcut {
      #expect(ctx.controller.panel.onShortcutKey?(key) == true)
      await ctx.controller.voiceShortcutTask?.value
    } else {
      await ctx.controller.toggleVoiceInput()
    }

    #expect(ctx.appState.settings.voiceInput.isVoiceInputEnabled)
    #expect(ctx.appState.settings.voiceInput.speechAnalyzerLocale == "ja-JP")
    ctx.controller.cancel()
  }
}
