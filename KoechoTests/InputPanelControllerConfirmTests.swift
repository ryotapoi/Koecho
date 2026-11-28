import AppKit
import Foundation
import KoechoCore
import KoechoPlatform
import SwiftUI
import Testing

@testable import Koecho

// MARK: - confirm

extension InputPanelControllerTests {
  @Test func shortcutsPressedDuringConfirmationDoNotRunAfterFailure() async throws {
    let engine = MockVoiceInputEngine()
    let ctx = makeController(makeEngine: { engine })
    let voice = ctx.appState.settings.voiceInput
    let voiceKey = ShortcutKey(modifiers: [.control], character: "v")
    let scriptKey = ShortcutKey(modifiers: [.control], character: "p")
    let script = Script(name: "Prompt", scriptPath: "cat", shortcutKey: scriptKey, requiresPrompt: true)
    voice.isVoiceInputEnabled = true
    voice.voiceInputShortcutKey = voiceKey
    ctx.appState.settings.script.scripts = [script]
    ctx.controller.showPanel()
    await Task.yield()
    let view = try #require(findVoiceInputTextView(in: ctx.controller))
    view.replaceText("hello")
    ctx.appState.setInputText("hello")
    ctx.appState.frontmostApplication = nil

    let finishStop = AsyncStream<Void>.makeStream()
    defer { finishStop.continuation.finish() }
    let panel = ctx.controller.panel
    engine.onStop = {
      guard engine.stopCallCount == 1 else { return }
      for await _ in finishStop.stream { break }
      #expect(panel.onShortcutKey?(voiceKey) == true)
      #expect(panel.onShortcutKey?(scriptKey) == true)
    }
    let confirmation = Task.immediate { @MainActor in await ctx.controller.confirm() }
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
    let voiceKey = ShortcutKey(modifiers: [.control], character: "v")
    let cycleKey = ShortcutKey(modifiers: [.control], character: "a")
    let manualKey = ShortcutKey(modifiers: [.control], character: "p")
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
      scriptSettings: scripts, isProcessingConfirmation: { ctx.controller.isProcessingConfirmation })
    let automaticSelection = menu.selection(for: scripts.scripts.first?.id)
    let noSelection = menu.selection(for: nil)
    let settingsToggle = VoiceInputSection(
      voiceInput: voice, isProcessingConfirmation: { ctx.controller.isProcessingConfirmation },
      onSpeechLocalesChanged: {}
    ).voiceInputEnabled

    ctx.controller.showPanel()
    await Task.yield()
    let view = try #require(findVoiceInputTextView(in: ctx.controller))
    let panel = ctx.controller.panel
    ctx.appState.setInputText("hello")
    view.replaceText("hello", selecting: NSRange(location: 5, length: 0))
    ctx.controller.voiceCoordinator.handleCursorMoved(5)
    ctx.appState.frontmostApplication = NSRunningApplication.current

    let finishStop = AsyncStream<Void>.makeStream()
    defer { finishStop.continuation.finish() }
    engine.onStop = {
      guard engine.stopCallCount == 1 else { return }
      for await _ in finishStop.stream { break }
    }
    let confirm = Task.immediate { @MainActor in await ctx.controller.confirm() }
    try #require(engine.state == .stopping)
    #expect(!view.isEditable)
    view.insertText("!", replacementRange: NSRange(location: NSNotFound, length: 0))
    #expect(view.string == "hello")

    #expect(panel.onShortcutKey?(ShortcutKey(modifiers: [.command], character: "r")) == true)
    #expect(panel.onShortcutKey?(ShortcutKey(modifiers: [.command, .shift], character: "r")) == true)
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
    ctx.appState.frontmostApplication = NSRunningApplication.current

    let finishStop = AsyncStream<Void>.makeStream()
    defer { finishStop.continuation.finish() }
    engine.onStop = { for await _ in finishStop.stream { break } }
    let confirm = Task.immediate { @MainActor in await ctx.controller.confirm() }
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
      ctx.appState.frontmostApplication = NSRunningApplication.current
      await ctx.controller.confirm()
    }

    #expect(ctx.paster.pastedTexts == ["first", "second"])
    #expect(ctx.paster.pastedDelays == [2, 10])
  }

  @Test func escapeWithPromptDuringSpeechStopCancelsConfirmation() async throws {
    let engine = MockVoiceInputEngine()
    let ctx = makeController(makeEngine: { engine })
    let shortcut = ShortcutKey(modifiers: [.control], character: "p")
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
    ctx.appState.frontmostApplication = NSRunningApplication.current

    let panel = ctx.controller.panel
    try #require(panel.onShortcutKey?(shortcut) == true)
    await ctx.controller.shortcutScriptTask?.value
    try #require(ctx.appState.promptScript == script)
    let speechDelegate = try #require(engine.delegate)

    let finishStop = AsyncStream<Void>.makeStream()
    defer { finishStop.continuation.finish() }
    engine.onStop = { for await _ in finishStop.stream { break } }
    let confirmation = Task.immediate { @MainActor in await ctx.controller.confirm() }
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
    ctx.appState.frontmostApplication = NSRunningApplication.current

    let stopStarted = AsyncStream<Void>.makeStream()
    let finishStop = AsyncStream<Void>.makeStream()
    engine.onStop = {
      // Model the real engine's immediate return on a second stop request.
      guard engine.stopCallCount == 1 else { return }
      stopStarted.continuation.yield(())
      for await _ in finishStop.stream { break }
    }
    defer {
      stopStarted.continuation.finish()
      finishStop.continuation.finish()
    }
    let confirmTask = Task { await ctx.controller.confirm() }
    for await _ in stopStarted.stream { break }

    await ctx.controller.confirm()
    await ctx.controller.confirm()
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
    #expect(ctx.historyStore.entries.map(\.text) == [expected])
    #expect(ctx.appState.lastContent == expected)
    #expect(!ctx.appState.isInputPanelVisible)

    ctx.controller.showPanel()
    await Task.yield()
    textView.replaceText("next")
    ctx.appState.setInputText("next")
    ctx.appState.frontmostApplication = NSRunningApplication.current
    await ctx.controller.confirm()
    #expect(ctx.paster.pastedTexts == [expected, "next"])
  }

  @Test(arguments: [true, false], [true, false])
  func confirmationWaitsForSpeechDuringRecognitionSwitch(changesLanguage: Bool, autoRun: Bool) async throws {
    var engines: [MockVoiceInputEngine] = []
    let ctx = makeController(makeEngine: {
      let engine = MockVoiceInputEngine()
      engines.append(engine)
      return engine
    })
    ctx.appState.settings.voiceInput.speechAnalyzerLocale = "ja-JP"
    if autoRun {
      let script = Script(name: "Upper", scriptPath: "tr a-z A-Z")
      ctx.appState.settings.script.scripts = [script]
      ctx.appState.settings.script.autoRunScriptId = script.id
    }
    ctx.controller.showPanel()
    await Task.yield()
    let engine = try #require(engines.last)
    let textView = try #require(findVoiceInputTextView(in: ctx.controller))
    textView.replaceText("hello")
    ctx.appState.setInputText("hello")
    ctx.controller.voiceCoordinator.handleCursorMoved(5)
    ctx.appState.frontmostApplication = NSRunningApplication.current
    engine.delegate?.voiceInput(didUpdateVolatile: " wor")
    try #require(textView.string == "hello wor")

    let finishStop = AsyncStream<Void>.makeStream()
    defer { finishStop.continuation.finish() }
    var isFirstStop = true
    engine.onStop = {
      // SpeechAnalyzerEngine returns immediately from a second stop request.
      guard isFirstStop else { return }
      isFirstStop = false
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

    let confirmTask = Task.immediate { @MainActor in await ctx.controller.confirm() }
    #expect(ctx.paster.pastedTexts.isEmpty)
    #expect(ctx.appState.isInputPanelVisible)
    #expect(textView.string == "hello wor")

    engine.delegate?.voiceInput(didFinalize: " world")
    finishStop.continuation.finish()
    await switchTask.value
    await confirmTask.value

    let expected = autoRun ? "HELLO WORLD" : "hello world"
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
    ctx.appState.frontmostApplication = NSRunningApplication.current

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
    let oldConfirmation = Task.immediate { @MainActor in await ctx.controller.confirm() }

    ctx.controller.cancel()
    ctx.controller.showPanel()
    await Task.yield()
    let currentEngine = try #require(engines.last)
    try #require(currentEngine !== oldEngine)
    textView.replaceText("new")
    ctx.appState.setInputText("new")
    ctx.appState.frontmostApplication = NSRunningApplication.current
    currentEngine.onStop = {
      for await _ in finishCurrentStop.stream { break }
    }

    let currentConfirmation = Task.immediate { @MainActor in await ctx.controller.confirm() }
    try #require(currentEngine.state == .stopping)
    finishOldStop.continuation.finish()
    await switchTask.value
    await oldConfirmation.value

    #expect(ctx.paster.pastedTexts.isEmpty)
    #expect(ctx.appState.isInputPanelVisible)
    #expect(textView.string == "new")
    #expect(!textView.isEditable)

    finishCurrentStop.continuation.finish()
    await currentConfirmation.value
    #expect(ctx.paster.pastedTexts == ["new"])
    #expect(ctx.historyStore.entries.map(\.text) == ["new"])
  }

  @Test func confirmSuccessClearsState() async {
    let paster = MockPaster()
    let ctx = makeController(paster: paster)

    ctx.controller.showPanel()
    ctx.appState.setInputText("hello")
    ctx.appState.frontmostApplication = NSRunningApplication.current

    await ctx.controller.confirm()

    #expect(ctx.appState.isInputPanelVisible == false)
    #expect(ctx.appState.inputText == "")
    #expect(ctx.appState.frontmostApplication == nil)
    #expect(ctx.appState.errorMessage == nil)
    #expect(paster.pastedTexts == ["hello"])
    #expect(ctx.appState.lastContent == "hello")
  }

  @Test func confirmFailureShowsError() async {
    let paster = MockPaster()
    paster.errorToThrow = ClipboardPasterError.accessibilityNotTrusted
    let ctx = makeController(paster: paster)

    ctx.controller.showPanel()
    ctx.appState.setInputText("hello")
    ctx.appState.frontmostApplication = NSRunningApplication.current

    await ctx.controller.confirm()

    #expect(ctx.appState.isInputPanelVisible == true)
    #expect(ctx.appState.inputText == "hello")
    #expect(ctx.appState.errorMessage != nil)
    #expect(paster.restoreClipboardCallCount == 1)
  }

  @Test(arguments: [ClipboardPasterError.accessibilityNotTrusted, .failedToCreateCGEvent])
  func pasteFailureRetriesSameTargetWithoutRestartingVoiceInput(error: ClipboardPasterError)
    async throws
  {
    let paster = MockPaster()
    paster.errorToThrow = error
    let engine = MockVoiceInputEngine()
    let ctx = makeController(paster: paster, makeEngine: { engine })
    let targetApp = NSRunningApplication.current

    ctx.controller.showPanel()
    await Task.yield()
    let textView = try #require(findVoiceInputTextView(in: ctx.controller))
    let startCallCountBeforeFailure = engine.startCallCount
    // The mock paster cannot exercise real TCC; it fixes the controller's
    // transformed-text, target, retry, history, and cleanup contract.
    textView.replaceText("こんにちは")
    ctx.appState.setInputText("こんにちは")
    ctx.appState.frontmostApplication = targetApp

    await ctx.controller.confirm()

    #expect(ctx.appState.isInputPanelVisible)
    #expect(ctx.controller.panel.isVisible)
    #expect(ctx.appState.inputText == "こんにちは")
    #expect(textView.string == "こんにちは")
    #expect(ctx.appState.errorMessage != nil)
    #expect(ctx.historyStore.entries.isEmpty)
    #expect(ctx.appState.lastContent == "こんにちは")
    #expect(paster.restoreClipboardCallCount == 1)
    #expect(ctx.appState.frontmostApplication === targetApp)
    #expect(engine.startCallCount == startCallCountBeforeFailure)

    paster.errorToThrow = nil
    await ctx.controller.confirm()

    #expect(paster.pastedTexts == ["こんにちは"])
    #expect(paster.pastedApplications.count == 2)
    #expect(paster.pastedApplications[0] === targetApp)
    #expect(paster.pastedApplications[1] === targetApp)
    #expect(ctx.appState.isInputPanelVisible == false)
    #expect(ctx.appState.frontmostApplication == nil)
    #expect(ctx.appState.inputText == "")
    #expect(ctx.historyStore.entries.map(\.text) == ["こんにちは"])
  }

  @Test func accessibilityFailureRehydratesEditorForImmediateRetryWithoutRestartingVoiceInput()
    async throws
  {
    let paster = MockPaster()
    paster.errorToThrow = ClipboardPasterError.accessibilityNotTrusted
    let engine = MockVoiceInputEngine()
    let ctx = makeController(paster: paster, makeEngine: { engine })
    let targetApp = NSRunningApplication.current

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

    ctx.controller.showPanel()
    await Task.yield()
    let textView = try #require(findVoiceInputTextView(in: ctx.controller), "textView not found")
    let startCallCountBeforeFailure = engine.startCallCount
    let stopCallCountBeforeFailure = engine.stopCallCount
    let cancelCallCountBeforeFailure = engine.cancelCallCount
    let text = "こんにちは"
    ctx.appState.setInputText(text)
    ctx.appState.frontmostApplication = targetApp
    // orderOut does not clear NSWindow.firstResponder in this test host, so
    // model the focus transfer that occurs while the target app is activated.
    paster.onPasteAttempt = {
      ctx.controller.panel.initialFirstResponder = focusSink
      ctx.controller.panel.makeFirstResponder(nil)
      #expect(ctx.controller.panel.firstResponder !== textView)
    }

    await ctx.controller.confirm()
    await Task.yield()

    #expect(ctx.appState.inputText == text)
    #expect(textView.string == text)
    #expect(ctx.controller.panel.firstResponder === textView)
    #expect(textView.selectedRange() == NSRange(location: (text as NSString).length, length: 0))
    #expect(ctx.appState.frontmostApplication === targetApp)
    #expect(engine.startCallCount == startCallCountBeforeFailure)
    #expect(engine.stopCallCount == stopCallCountBeforeFailure + 1)
    #expect(engine.cancelCallCount == cancelCallCountBeforeFailure)
    #expect(engine.state == .idle)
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
    ctx.appState.frontmostApplication = NSRunningApplication.current

    await ctx.controller.confirm()

    #expect(paster.pastedTexts == [isAutomatic ? "こんばんは" : "こんにちは"])
  }

  @Test func terminatedTargetCancelsRetryAndReopensEmptyPanel() async {
    let paster = MockPaster()
    paster.errorToThrow = ClipboardPasterError.targetAppTerminated
    let ctx = makeController(paster: paster)

    ctx.controller.showPanel()
    ctx.appState.setInputText("hello")
    ctx.appState.frontmostApplication = NSRunningApplication.current

    await ctx.controller.confirm()

    #expect(paster.restoreClipboardCallCount == 1)
    #expect(ctx.appState.lastContent == "hello")
    #expect(ctx.appState.isInputPanelVisible == true)
    #expect(ctx.appState.frontmostApplication == nil)
    #expect(ctx.appState.inputText == "")
    #expect(
      ctx.appState.errorMessage == String(localized: "Target application has been terminated."))
  }

  @Test func confirmWithEmptyTextActsAsCancel() async {
    let ducker = MockVolumeDucker()
    let ctx = makeController(ducker: ducker)

    ctx.controller.showPanel()
    ctx.appState.retainLastContent("hello")
    ctx.appState.setInputText("   \n  ")
    ctx.appState.frontmostApplication = NSRunningApplication.current

    await ctx.controller.confirm()

    #expect(ctx.appState.isInputPanelVisible == false)
    #expect(ctx.appState.inputText == "")
    #expect(ctx.appState.frontmostApplication == nil)
    #expect(ctx.paster.restoreClipboardCallCount == 1)
    #expect(ctx.historyStore.entries.isEmpty)
    #expect(ctx.appState.lastContent == "hello")
    #expect(ducker.restoreCallCount == 1)
  }

  @Test func confirmWhenNotVisibleIsNoop() async {
    let paster = MockPaster()
    let ctx = makeController(paster: paster)
    ctx.appState.setInputText("retained")
    ctx.appState.frontmostApplication = NSRunningApplication.current

    await ctx.controller.confirm()

    #expect(paster.pastedTexts.isEmpty)
    #expect(ctx.appState.inputText == "retained")
    #expect(paster.restoreClipboardCallCount == 0)
  }

  @Test func confirmWithNoTargetAppSetsError() async {
    let ctx = makeController()

    ctx.controller.showPanel()
    ctx.appState.setInputText("hello")
    ctx.appState.offerScriptUndo(restoring: "before")
    ctx.appState.frontmostApplication = nil

    await ctx.controller.confirm()

    #expect(ctx.appState.lastContent == "hello")
    #expect(ctx.appState.errorMessage == String(localized: "No target application"))
    #expect(ctx.appState.isInputPanelVisible == true)
    #expect(ctx.appState.scriptUndoText == nil)
  }

  @Test func cancelDuringConfirmIsIgnored() async throws {
    let paster = MockPaster()
    let ctx = makeController(paster: paster)

    ctx.controller.showPanel()
    ctx.appState.setInputText("hello")
    ctx.appState.frontmostApplication = NSRunningApplication.current

    paster.suspendsPaste = true

    let confirmTask = Task { @MainActor in
      await ctx.controller.confirm()
    }
    await paster.waitForPasteStart()

    ctx.controller.cancel()
    #expect(paster.restoreClipboardCallCount == 0)

    paster.finishPaste()
    await confirmTask.value

    #expect(ctx.appState.isInputPanelVisible == false)
    #expect(ctx.appState.inputText == "")
    #expect(paster.pastedTexts == ["hello"])
    #expect(ctx.appState.lastContent == "hello")
  }

  @Test func cancelCallsRestoreClipboard() {
    let paster = MockPaster()
    let ctx = makeController(paster: paster)

    ctx.controller.showPanel()
    ctx.controller.cancel()

    #expect(paster.restoreClipboardCallCount == 1)
  }

  // MARK: - History

  @Test func confirmDoesNotRecordWhenDisabled() async {
    let paster = MockPaster()
    let ctx = makeController(paster: paster)

    ctx.appState.settings.history.isHistoryEnabled = false

    ctx.controller.showPanel()
    ctx.appState.setInputText("hello")
    ctx.appState.frontmostApplication = NSRunningApplication.current

    await ctx.controller.confirm()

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
    ctx.appState.frontmostApplication = NSRunningApplication.current

    await ctx.controller.confirm()

    #expect(ctx.historyStore.entries.isEmpty)
    #expect(ctx.appState.lastContent == "hello")
    #expect(ctx.appState.scriptUndoText == nil)
  }
}
