import AppKit
import Foundation
import KoechoCore
import KoechoPlatform
import Testing

@testable import Koecho

extension InputPanelControllerTests {
  @Test(arguments: [false, true])
  func cancelEntirePanelClosesWithoutRunningAutoScriptOrPasting(promptIsOpen: Bool) async throws {
    let shortcut = ShortcutKey(modifiers: [.control], character: "p")!
    let promptScript = Script(
      name: "Prompt", scriptPath: "cat", shortcutKey: shortcut, requiresPrompt: true)
    let autoScript = Script(name: "Uppercase", scriptPath: "tr a-z A-Z")
    var scriptRunnerCount = 0
    let ctx = makeController(makeScriptRunner: {
      scriptRunnerCount += 1
      return ScriptRunner(timeout: 5)
    })
    ctx.appState.settings.voiceInput.isVoiceInputEnabled = false
    ctx.appState.settings.script.scripts = [promptScript, autoScript]
    ctx.appState.settings.script.autoRunScriptId = autoScript.id

    ctx.controller.showPanel()
    await Task.yield()
    let textView = try #require(findVoiceInputTextView(in: ctx.controller))
    textView.insertText("cancel me", replacementRange: NSRange(location: 0, length: 0))
    try #require(ctx.appState.inputText == "cancel me")
    if promptIsOpen {
      try #require(ctx.controller.panel.onShortcutKey?(shortcut) == true)
      await ctx.controller.shortcutScriptTask?.value
      try #require(ctx.appState.promptScript == promptScript)
    }

    ctx.controller.cancelEntirePanel()

    #expect(!ctx.appState.isInputPanelVisible)
    #expect(!ctx.controller.panel.isVisible)
    #expect(ctx.appState.promptScript == nil)
    #expect(ctx.appState.lastContent == "cancel me")
    #expect(scriptRunnerCount == 0)
    #expect(ctx.paster.pastedTexts.isEmpty)

    ctx.controller.showPanel()
    await Task.yield()
    let reopenedTextView = try #require(findVoiceInputTextView(in: ctx.controller))
    #expect(ctx.controller.panel.isVisible)
    #expect(ctx.appState.inputText.isEmpty)
    #expect(reopenedTextView.string.isEmpty)

    reopenedTextView.insertText("confirm me", replacementRange: NSRange(location: 0, length: 0))
    let confirmation = try #require(ctx.controller.confirm())
    await confirmation.value
    #expect(scriptRunnerCount == 1)
    #expect(ctx.paster.pastedTexts == ["CONFIRM ME"])
  }

  @Test func confirmKeepsAcceptedTargetWhileAutoRunScriptWaits() async throws {
    let files = FileManager.default
    let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try files.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: directory) }
    let started = directory.appendingPathComponent("started").path
    let release = directory.appendingPathComponent("release").path
    let script = Script(
      name: "Uppercase",
      scriptPath: """
        : > '\(started)'
        while [ ! -f '\(release)' ]; do /bin/sleep 0.01; done
        tr a-z A-Z
        """
    )
    let ctx = makeController(makeScriptRunner: { ScriptRunner(timeout: 10, killDelay: 0.1) })
    ctx.appState.settings.voiceInput.isVoiceInputEnabled = false
    ctx.appState.settings.script.scripts = [script]
    ctx.appState.settings.script.autoRunScriptId = script.id
    ctx.controller.showPanel()
    ctx.appState.setInputText("hello")

    let confirm = try #require(ctx.controller.confirm())
    defer { ctx.controller.cancel() }
    let deadline = ContinuousClock.now + .seconds(5)
    while !files.fileExists(atPath: started), ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    try #require(files.fileExists(atPath: started))
    #expect(ctx.paster.pastedApplications.isEmpty)
    ctx.foreground.activate(ctx.foreground.applicationB)
    try #require(files.createFile(atPath: release, contents: nil))
    await confirm.value

    #expect(ctx.paster.pastedTexts == ["HELLO"])
    #expect(ctx.paster.pastedApplications.first === ctx.foreground.applicationA)
    #expect(ctx.paster.pastedApplications.count == 1)
    #expect(ctx.historyStore.entries.map(\.text) == ["HELLO"])
  }

  @Test func clearStateClearsScriptState() {
    let ctx = makeController()

    ctx.controller.showPanel()
    let script = Script(name: "Test", scriptPath: "/tmp/test.sh", requiresPrompt: true)
    ctx.appState.advanceInputPanel(.showPrompt(script))
    beginTestManualScript(in: ctx.appState, script: script)
    ctx.appState.promptText = "prompt"
    ctx.appState.offerScriptUndo(restoring: "before")

    ctx.controller.cancel()

    #expect(ctx.appState.inputPanel.isRunningScript == false)
    #expect(ctx.appState.promptScript == nil)
    #expect(ctx.appState.promptText == "")
    #expect(ctx.appState.scriptUndoText == nil)
  }

  @Test func confirmedTextEditInvalidatesScriptUndo() {
    let ctx = makeController()
    ctx.controller.showPanel()
    ctx.appState.setInputText("after")
    ctx.appState.offerScriptUndo(restoring: "before")

    ctx.controller.handleTextChanged("edited")

    #expect(ctx.appState.scriptUndoText == nil)
  }

  @Test func markedTextEditInvalidatesScriptUndo() async throws {
    let ctx = makeController()
    ctx.controller.showPanel()
    await Task.yield()
    let textView = try #require(findVoiceInputTextView(in: ctx.controller))
    ctx.appState.setInputText("after")
    textView.replaceText("after")
    ctx.appState.offerScriptUndo(restoring: "before")

    textView.setMarkedText(
      "あ",
      selectedRange: NSRange(location: 1, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0)
    )

    #expect(textView.hasMarkedText())
    #expect(ctx.appState.scriptUndoText == nil)
  }

  @Test func showPanelDiscardsPreviousScriptUndo() {
    let ctx = makeController()
    ctx.appState.offerScriptUndo(restoring: "before")

    ctx.controller.showPanel()

    #expect(ctx.appState.scriptUndoText == nil)
  }

  @Test func confirmWhileRunningScriptIsNoop() async {
    let ctx = makeController()

    ctx.controller.showPanel()
    ctx.appState.setInputText("hello")
    beginTestManualScript(in: ctx.appState)

    await ctx.controller.confirm()?.value

    #expect(ctx.appState.isInputPanelVisible == true)
    #expect(ctx.appState.inputText == "hello")
  }

  @Test(arguments: [false, true])
  func promptKeepsBodySelectionAndRestoresKeyboardInput(useEscape: Bool) async throws {
    let engine = MockVoiceInputEngine()
    let ctx = makeController(makeEngine: { engine })
    let panel = ctx.controller.panel
    let script = Script(name: "Prompt", scriptPath: "cat", requiresPrompt: true)
    ctx.appState.settings.voiceInput.isVoiceInputEnabled = false

    func waitFor(_ condition: () -> Bool) async throws {
      let deadline = ContinuousClock.now + .seconds(2)
      while !condition(), ContinuousClock.now < deadline {
        panel.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(10))
      }
      try #require(condition())
    }

    ctx.controller.showPanel()
    let body = try #require(findVoiceInputTextView(in: ctx.controller))
    try await waitFor { panel.firstResponder === body }
    body.insertText("left right", replacementRange: NSRange(location: 0, length: 0))
    let originalSelection = NSRange(location: 5, length: useEscape ? 0 : 2)
    body.setSelectedRange(originalSelection)

    let contentView = try #require(panel.contentView)
    let bodyPoint = NSPoint(x: body.bounds.minX + 8, y: body.bounds.minY + 8)
    func hitIsInEditor() -> Bool {
      let point = contentView.superview?.convert(bodyPoint, from: body) ?? body.convert(bodyPoint, to: nil)
      let hit = contentView.hitTest(point)
      return hit?.isDescendant(of: body.enclosingScrollView ?? body) == true
    }
    try #require(hitIsInEditor())

    ctx.appState.advanceInputPanel(.showPrompt(script))
    try await waitFor { (panel.firstResponder as? NSTextView)?.isFieldEditor == true }
    #expect(!body.isEditable)
    #expect(!body.acceptsFirstResponder)
    #expect(!hitIsInEditor())
    #expect(body.selectedRange() == originalSelection)

    let letter = try #require(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
      windowNumber: panel.windowNumber, context: nil, characters: "x",
      charactersIgnoringModifiers: "x", isARepeat: false, keyCode: 7))
    panel.sendEvent(letter)
    try await waitFor { ctx.appState.promptText == "x" }
    engine.delegate?.voiceInput(didFinalize: " spoken")
    #expect(ctx.appState.promptText == "x spoken")
    #expect(ctx.appState.inputText == "left right")
    #expect(body.selectedRange() == originalSelection)

    if useEscape {
      panel.cancelOperation(nil)
    } else {
      ctx.controller.cancelPrompt()
    }
    try await waitFor { panel.firstResponder === body }

    #expect(ctx.appState.promptScript == nil)
    expectVisibleWithoutTakingFocus(panel)
    #expect(panel.isKeyWindow)
    #expect(body.isEditable)
    #expect(body.selectedRange() == originalSelection)
    #expect(hitIsInEditor())

    let leftArrow = try #require(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
      windowNumber: panel.windowNumber, context: nil, characters: "\u{F702}",
      charactersIgnoringModifiers: "\u{F702}", isARepeat: false, keyCode: 123))
    panel.sendEvent(leftArrow)
    let insertionPosition = useEscape ? 4 : 5
    #expect(body.selectedRange() == NSRange(location: insertionPosition, length: 0))
    panel.sendEvent(letter)
    #expect(ctx.appState.inputText == (useEscape ? "leftx right" : "left xright"))
    engine.delegate?.voiceInput(didFinalize: " spoken")
    #expect(ctx.appState.inputText == (useEscape ? "leftx spoken right" : "left x spokenright"))
  }

  @Test func escapeWhilePromptCancelsPromptOnly() async throws {
    let shortcut = ShortcutKey(modifiers: [.control], character: "p")!
    let script = Script(name: "Prompt", scriptPath: "cat", shortcutKey: shortcut, requiresPrompt: true)
    let ctx = makeController()
    ctx.appState.settings.script.scripts = [script]

    ctx.controller.showPanel()
    #expect(ctx.controller.panel.onShortcutKey?(shortcut) == true)
    await ctx.controller.shortcutScriptTask?.value
    #expect(ctx.appState.promptScript == script)
    ctx.appState.promptText = "prompt"
    ctx.appState.volatilePromptText = "volatile"
    ctx.controller.voiceCoordinator.currentVoiceTarget = .prompt

    ctx.appState.retainLastContent("previous")
    ctx.controller.panel.onEscape?()

    #expect(ctx.appState.promptScript == nil)
    #expect(ctx.appState.promptText == "")
    #expect(ctx.appState.volatilePromptText == "")
    #expect(ctx.appState.lastContent == "previous")
    #expect(ctx.controller.voiceCoordinator.currentVoiceTarget == .textEditor)
    #expect(ctx.appState.isInputPanelVisible == true)
  }

  @Test(arguments: [false, true])
  func promptedScriptSelectsTargetOnlyWhenPanelConfirms(runScript: Bool) async {
    let shortcut = ShortcutKey(modifiers: [.control], character: "p")!
    let script = Script(name: "Prompt", scriptPath: "tr a-z A-Z", shortcutKey: shortcut, requiresPrompt: true)
    let ctx = makeController()
    ctx.appState.settings.voiceInput.isVoiceInputEnabled = false
    ctx.appState.settings.script.scripts = [script]
    ctx.controller.showPanel()
    await Task.yield()
    ctx.appState.setInputText("hello")

    #expect(ctx.controller.panel.onShortcutKey?(shortcut) == true)
    await ctx.controller.shortcutScriptTask?.value
    #expect(ctx.appState.promptScript == script)
    #expect(!ctx.controller.isProcessingConfirmation)
    if runScript {
      #expect(ctx.controller.panel.onShortcutKey?(shortcut) == true)
      await ctx.controller.shortcutScriptTask?.value
      #expect(ctx.appState.promptScript == nil)
    }
    #expect(ctx.paster.pastedApplications.isEmpty)

    ctx.foreground.activate(ctx.foreground.applicationB)
    await ctx.controller.confirm()?.value

    #expect(ctx.paster.pastedTexts == [runScript ? "HELLO" : "hello"])
    #expect(ctx.paster.pastedApplications.first === ctx.foreground.applicationB)
  }

  @Test func cancelDuringScriptDiscardsResult() async throws {
    let shortcut = ShortcutKey(modifiers: [.control], character: "s")!
    let script = Script(name: "Slow", scriptPath: "sleep 0.5 && echo done", shortcutKey: shortcut)
    let ctx = makeController()
    ctx.appState.settings.script.scripts = [script]

    ctx.controller.showPanel()
    ctx.appState.setInputText("original")

    #expect(ctx.controller.panel.onShortcutKey?(shortcut) == true)
    await Task.yield()

    ctx.controller.cancel()

    await ctx.controller.shortcutScriptTask?.value

    #expect(ctx.appState.inputText == "")
    #expect(ctx.appState.isInputPanelVisible == false)
  }

  @Test(arguments: [false, true])
  func escapeStopsScriptAndOldCompletionCannotClearNextRun(autoRun: Bool) async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let ctx = makeController(makeScriptRunner: { ScriptRunner(timeout: 20, killDelay: 0.2) })
    let shortcut = ShortcutKey(modifiers: [.control], character: "s")!
    func script(_ name: String) -> Script {
      Script(name: name, scriptPath: "trap '' TERM; echo $$ > '\(directory.path)/\(name)'; while :; do :; done", shortcutKey: shortcut)
    }
    func waitForPID(_ name: String) async throws -> Int32 {
      let marker = directory.appendingPathComponent(name)
      let deadline = ContinuousClock.now + .seconds(5)
      func writtenPID() -> Int32? {
        guard let contents = try? String(contentsOf: marker, encoding: .utf8), contents.hasSuffix("\n") else { return nil }
        return Int32(contents.trimmingCharacters(in: .whitespacesAndNewlines))
      }
      while writtenPID() == nil, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(10))
      }
      return try #require(writtenPID())
    }
    func waitForExit(_ pid: Int32) async throws {
      let deadline = ContinuousClock.now + .seconds(5)
      while kill(pid, 0) == 0, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(10))
      }
      #expect(kill(pid, 0) == -1 && errno == ESRCH)
    }
    let first = script("first")
    ctx.appState.settings.script.scripts = [first]
    ctx.appState.settings.script.autoRunScriptId = autoRun ? first.id : nil
    ctx.controller.showPanel()
    ctx.appState.setInputText("original")
    let firstTask: Task<Void, Never>
    if autoRun {
      firstTask = try #require(ctx.controller.confirm())
    } else {
      #expect(ctx.controller.panel.onShortcutKey?(shortcut) == true)
      firstTask = try #require(ctx.controller.shortcutScriptTask)
    }
    let firstPID = try await waitForPID("first")
    findVoiceInputTextView(in: ctx.controller)?.replaceText("original")
    ctx.controller.panel.onEscape?()
    ctx.controller.showPanel()
    let second = script("second")
    ctx.appState.settings.script.scripts = [second]
    ctx.appState.settings.script.autoRunScriptId = nil
    ctx.appState.setInputText("new text")
    findVoiceInputTextView(in: ctx.controller)?.replaceText("new text")
    #expect(ctx.controller.panel.onShortcutKey?(shortcut) == true)
    let secondTask = try #require(ctx.controller.shortcutScriptTask)
    let secondPID = try await waitForPID("second")
    await firstTask.value
    try await waitForExit(firstPID)
    #expect(ctx.appState.inputPanel.isRunningScript)
    #expect(ctx.appState.lastContent == "original")
    #expect(ctx.appState.inputText == "new text")
    #expect(ctx.appState.errorMessage == nil)
    #expect(kill(secondPID, 0) == 0)
    #expect(ctx.paster.pastedTexts.isEmpty)
    #expect(ctx.historyStore.entries.isEmpty)
    ctx.controller.panel.onEscape?()
    await secondTask.value
    #expect(ctx.appState.lastContent == "new text")
    try await waitForExit(secondPID)
    #expect(!ctx.appState.inputPanel.isRunningScript)
    ctx.controller.showPanel()
    ctx.appState.setInputText("recovery")
    findVoiceInputTextView(in: ctx.controller)?.replaceText("recovery")
    ctx.appState.settings.script.scripts = [Script(name: "Upper", scriptPath: "tr a-z A-Z", shortcutKey: shortcut)]
    #expect(ctx.controller.panel.onShortcutKey?(shortcut) == true)
    await ctx.controller.shortcutScriptTask?.value
    #expect(ctx.appState.inputText == "RECOVERY")
  }

  @Test func autoRunStopCancellationProtectsRedisplayedPanel() async throws {
    let ctx = makeController()
    let script = Script(name: "Upper", scriptPath: "tr a-z A-Z")
    ctx.appState.settings.script.scripts = [script]
    ctx.appState.settings.script.autoRunScriptId = script.id
    ctx.controller.showPanel()
    await Task.yield()
    let view = try #require(findVoiceInputTextView(in: ctx.controller))
    let engine = try #require(ctx.controller.voiceCoordinator.engine as? MockVoiceInputEngine)
    view.replaceText("original")
    ctx.appState.setInputText("original")
    ctx.controller.voiceCoordinator.moveVoiceInsertionPoint(toEndOf: "original")
    let entered = AsyncStream<Void>.makeStream()
    let release = AsyncStream<Void>.makeStream()
    engine.onStop = { [weak engine] in
      entered.continuation.yield(())
      for await _ in release.stream { break }
      engine?.delegate?.voiceInput(didFinalize: " stale")
    }
    let task = try #require(ctx.controller.confirm())
    for await _ in entered.stream { break }
    engine.delegate?.voiceInput(didFinalize: " spoken")
    #expect(ctx.appState.inputText == "original spoken")
    ctx.controller.cancel()
    ctx.controller.showPanel()
    await Task.yield()
    ctx.appState.setInputText("new")
    view.replaceText("new")
    release.continuation.yield(())
    await task.value
    #expect(ctx.appState.lastContent == "original spoken")
    #expect(view.string == "new")
    #expect(ctx.appState.inputText == "new")
    #expect(ctx.appState.isInputPanelVisible)
    #expect(ctx.paster.pastedTexts.isEmpty)
    #expect(ctx.historyStore.entries.isEmpty)
  }

  @Test(arguments: [false, true])
  func builtinShortcutCommitsJapaneseCompositionBeforeReplacingText(withSpeech: Bool) async throws {
    let engine = MockVoiceInputEngine()
    let ctx = makeController(makeEngine: { engine })
    let script = Script(
      id: UUID(), builtin: try #require(BuiltinScript(feature: .increaseIndent, indentationWidth: .two)),
      shortcutKey: ShortcutKey(modifiers: [.control], character: "i")!)
    ctx.appState.settings.script.scripts = [script]
    ctx.controller.showPanel()
    let view = try #require(findVoiceInputTextView(in: ctx.controller))
    view.insertText("前｜後", replacementRange: NSRange(location: 0, length: 0))
    view.setMarkedText(
      "かな", selectedRange: NSRange(location: 0, length: 2),
      replacementRange: NSRange(location: 1, length: 0))
    try #require(view.hasMarkedText())
    let original = "前かな｜後"
    let committed = withSpeech ? "前かな音声｜後" : original
    let onDisplayTextChanged = view.onDisplayTextChanged
    var committedBeforeReplacement = false
    view.onDisplayTextChanged = {
      if view.string == original, !view.hasMarkedText() { committedBeforeReplacement = true }
      onDisplayTextChanged?()
    }
    defer { view.onDisplayTextChanged = onDisplayTextChanged }

    if withSpeech {
      engine.emitFinal("音声")
      #expect(view.string == committed)
      #expect(ctx.appState.inputText == committed)
    }

    let panel = ctx.controller.panel
    let event = try #require(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [.control], timestamp: 0,
      windowNumber: panel.windowNumber, context: nil, characters: "i",
      charactersIgnoringModifiers: "i", isARepeat: false, keyCode: 34))
    try #require(panel.performKeyEquivalent(with: event))
    await ctx.controller.shortcutScriptTask?.value

    #expect(committedBeforeReplacement)
    #expect(!view.hasMarkedText())
    #expect(view.string == "  " + committed)
    #expect(ctx.appState.inputText == "  " + committed)
    #expect(view.selectedRange() == NSRange(location: 0, length: 2 + committed.utf16.count))
    #expect(ctx.appState.scriptUndoText == committed)
    ctx.controller.undoLastScript()
    #expect(view.string == committed)
    #expect(ctx.appState.inputText == committed)
  }

  @Test func manualScriptLocksEditorWithAnActiveJapaneseComposition() async throws {
    let engine = MockVoiceInputEngine()
    let ducker = MockVolumeDucker()
    let ctx = makeController(makeEngine: { engine }, ducker: ducker)
    let shortcut = ShortcutKey(modifiers: [.command, .shift], character: "c")!
    let script = Script(name: "Uppercase", scriptPath: "tr a-z A-Z", shortcutKey: shortcut)
    ctx.appState.settings.script.scripts = [script]
    ctx.appState.settings.voiceInput.isVoiceInputEnabled = true
    ctx.controller.showPanel()
    await Task.yield()
    let view = try #require(findVoiceInputTextView(in: ctx.controller))
    view.insertText("body", replacementRange: NSRange(location: 0, length: 0))
    view.setMarkedText(
      "変換中", selectedRange: NSRange(location: 3, length: 0),
      replacementRange: NSRange(location: 4, length: 0))
    try #require(view.hasMarkedText())
    try #require(view.isEditable)

    let finishStop = AsyncStream<Void>.makeStream()
    defer { finishStop.continuation.finish() }
    engine.onStop = { for await _ in finishStop.stream { break } }
    let acceptsEdit = try #require(view.acceptsEdit)
    var refusedEditsWhileLocking = 0
    view.acceptsEdit = { action in
      let accepted = acceptsEdit(action)
      if case .edit = action, !accepted, view.isEditable, view.hasMarkedText() {
        refusedEditsWhileLocking += 1
        // Let AppKit unwind instead of overflowing if it keeps retrying the same marked range.
        return refusedEditsWhileLocking >= 3
      }
      return accepted
    }
    defer { view.acceptsEdit = acceptsEdit }
    try #require(ctx.controller.panel.onShortcutKey?(shortcut) == true)
    let manual = try #require(ctx.controller.shortcutScriptTask)
    for _ in 0..<100 where engine.state != .stopping { await Task.yield() }
    try #require(engine.state == .stopping)
    #expect(ducker.restoreCallCount == 0)
    #expect(refusedEditsWhileLocking == 0)
    #expect(!view.isEditable)
    #expect(!view.hasMarkedText())
    #expect(ctx.appState.inputText == "body変換中")
    view.insertText("追加", replacementRange: NSRange(location: NSNotFound, length: 0))
    #expect(view.string == "body変換中")

    finishStop.continuation.finish()
    await manual.value
    #expect(ducker.restoreCallCount == 0)
    #expect(ducker.duckCallCount == 1)
    #expect(view.isEditable)
    #expect(view.string == "BODY変換中")
    #expect(ctx.appState.inputText == "BODY変換中")
    #expect(ctx.appState.scriptUndoText == "body変換中")
  }

  @Test func manualScriptWaitsForAnExistingRecognitionStop() async throws {
    let engine = MockVoiceInputEngine()
    let ctx = makeController(makeEngine: { engine })
    let shortcut = ShortcutKey(modifiers: [.command, .shift], character: "c")!
    let script = Script(name: "Uppercase", scriptPath: "tr a-z A-Z", shortcutKey: shortcut)
    ctx.appState.settings.script.scripts = [script]
    ctx.appState.settings.voiceInput.isVoiceInputEnabled = true
    ctx.controller.showPanel()
    await Task.yield()
    let view = try #require(findVoiceInputTextView(in: ctx.controller))
    view.insertText("body", replacementRange: NSRange(location: 0, length: 0))
    engine.delegate?.voiceInput(didUpdateVolatile: " draft")

    let release = AsyncStream<Void>.makeStream()
    defer { release.continuation.finish() }
    engine.onStop = {
      for await _ in release.stream { break }
    }
    let disable = Task.immediate { @MainActor in await ctx.controller.toggleVoiceInput() }
    try #require(engine.stopCallCount == 1)
    try #require(ctx.controller.panel.onShortcutKey?(shortcut) == true)
    let manual = try #require(ctx.controller.shortcutScriptTask)
    for _ in 0..<100 where !ctx.appState.inputPanel.isRunningScript { await Task.yield() }
    try #require(ctx.appState.inputPanel.isRunningScript)
    #expect(!view.isEditable)
    #expect(engine.stopCallCount == 1)
    engine.delegate?.voiceInput(didFinalize: " words")
    #expect(ctx.appState.inputText == "body words")

    release.continuation.finish()
    await disable.value
    await manual.value

    #expect(ctx.appState.inputText == "BODY WORDS")
    #expect(view.finalizedString == "BODY WORDS")
    #expect(view.isEditable)
    #expect(!ctx.appState.inputPanel.isRunningScript)
  }

  @Test func manualResultIsInRealEditorBeforeFirstResumedFinalization() async throws {
    let ctx = makeController()
    let key = ShortcutKey(modifiers: [.control], character: "s")!
    ctx.appState.settings.script.scripts = [Script(name: "Upper", scriptPath: "tr a-z A-Z", shortcutKey: key)]
    ctx.controller.showPanel()
    await Task.yield()
    let view = try #require(findVoiceInputTextView(in: ctx.controller))
    view.replaceText("original")
    ctx.appState.setInputText("original")
    ctx.controller.voiceCoordinator.moveVoiceInsertionPoint(toEndOf: "original")
    ctx.controller.voiceCoordinator.voiceInput(didUpdateVolatile: " draft")
    #expect(ctx.controller.panel.onShortcutKey?(key) == true)
    await ctx.controller.shortcutScriptTask?.value
    #expect(view.string == "ORIGINAL DRAFT")
    #expect(ctx.appState.scriptUndoText == "original draft")
    ctx.controller.voiceCoordinator.voiceInput(didFinalize: " new")
    #expect(ctx.appState.inputText == "ORIGINAL DRAFT new")
    #expect(view.string == ctx.appState.inputText)
  }

  @Test func cmdShiftShortcutExecutesScript() async throws {
    let scriptPath = try makeScript("printf '%s' 'cmd-shift output'")
    let cmdShiftC = ShortcutKey(modifiers: [.command, .shift], character: "c")!
    let script = Script(name: "CmdShift", scriptPath: scriptPath, shortcutKey: cmdShiftC)
    let ctx = makeController()
    ctx.appState.settings.script.scripts = [script]

    ctx.controller.showPanel()
    ctx.appState.setInputText("original")

    let handled = ctx.controller.panel.onShortcutKey?(cmdShiftC)

    #expect(handled == true)
    await ctx.controller.shortcutScriptTask?.value
    #expect(ctx.appState.inputText == "cmd-shift output")
  }

  @Test func manualUndoRestoresEditorAndRecordsOnlyConfirmedResult() async throws {
    let shortcut = ShortcutKey(modifiers: [.control], character: "u")!
    let script = Script(name: "Upper", scriptPath: "tr a-z A-Z", shortcutKey: shortcut)
    let paster = MockPaster()
    let ctx = makeController(paster: paster)
    ctx.appState.settings.script.scripts = [script]

    ctx.controller.showPanel()
    await Task.yield()
    let textView = try #require(findVoiceInputTextView(in: ctx.controller))
    textView.replaceText("hello")
    ctx.appState.setInputText("hello")
    #expect(ctx.controller.panel.onShortcutKey?(shortcut) == true)
    await ctx.controller.shortcutScriptTask?.value
    #expect(ctx.appState.inputText == "HELLO")
    #expect(ctx.appState.scriptUndoText == "hello")
    #expect(ctx.historyStore.entries.isEmpty)

    ctx.controller.undoLastScript()
    #expect(ctx.appState.inputText == "hello")
    #expect(textView.string == "hello")
    #expect(ctx.appState.scriptUndoText == nil)
    #expect(ctx.controller.voiceCoordinator.voiceInsertionPoint == 5)
    #expect(ctx.historyStore.entries.isEmpty)

    await ctx.controller.confirm()?.value
    #expect(paster.pastedTexts == ["hello"])
    #expect(ctx.historyStore.entries.map(\.text) == ["hello"])
  }

  @Test func modifierMismatchDoesNotExecuteScript() {
    let cmdC = ShortcutKey(modifiers: [.command], character: "c")!
    let cmdShiftC = ShortcutKey(modifiers: [.command, .shift], character: "c")!
    let script = Script(name: "CmdC", scriptPath: "/bin/echo", shortcutKey: cmdC)
    let ctx = makeController()
    ctx.appState.settings.script.scripts = [script]

    ctx.controller.showPanel()
    ctx.appState.setInputText("original")

    let handled = ctx.controller.panel.onShortcutKey?(cmdShiftC)
    #expect(handled == false)
    #expect(ctx.appState.inputText == "original")
  }

  enum ConfirmedSpeech: CaseIterable {
    case displayed, unseen, locallyFinalized, locallyFinalizedWithUnicodeReplacement
    case deleted, deletedAfterSelection, deletedThenRepeated
    case deletedThenNewUtterance, previewWithoutFinalBeforeNewUtterance
    case previewWithoutFinalBeforeEmptyUtterance, noFinal
  }

  @Test(arguments: ConfirmedSpeech.allCases)
  func autoRunUsesSpeechResolvedAtStop(preview: ConfirmedSpeech) async throws {
    let engine = MockVoiceInputEngine()
    let ctx = makeController(makeEngine: { engine })
    let script = Script(name: "Prefix", scriptPath: "printf 'processed: '; cat")
    ctx.appState.settings.script.scripts = [script]
    ctx.appState.settings.script.autoRunScriptId = script.id
    ctx.appState.settings.replacement.isAutoReplacementEnabled = true
    ctx.appState.settings.replacement.addReplacementRule(
      ReplacementRule(pattern: "whole phrase", replacement: "replacement"))
    let unicodePrefix = preview == .locallyFinalizedWithUnicodeReplacement ? "e\u{301}" : ""
    ctx.controller.showPanel()
    await Task.yield()
    let view = try #require(findVoiceInputTextView(in: ctx.controller))
    view.insertText("  \(unicodePrefix)before|after  ", replacementRange: NSRange(location: 0, length: 0))
    let speechPosition = NSRange(location: 9 + unicodePrefix.utf16.count, length: 0)
    view.setSelectedRanges([NSValue(range: speechPosition)], affinity: .downstream, stillSelecting: false)

    if preview != .unseen {
      engine.delegate?.voiceInput(didUpdateVolatile: "whole")
      try #require(view.string == "  \(unicodePrefix)before|wholeafter  ")
    }
    if !unicodePrefix.isEmpty {
      ctx.appState.settings.replacement.addReplacementRule(
        ReplacementRule(pattern: unicodePrefix, replacement: "é"))
    }
    ctx.appState.settings.replacement.addReplacementRule(
      ReplacementRule(pattern: "!before", replacement: "updated"))
    let deleteRange = NSRange(location: 9, length: 5)
    switch preview {
    case .locallyFinalized:
      view.insertText("!", replacementRange: NSRange(location: 2, length: 0))
      try #require(view.string == "  updated|wholeafter  ")
    case .locallyFinalizedWithUnicodeReplacement:
      view.insertText("!", replacementRange: NSRange(location: 4, length: 0))
      try #require(view.string.utf16.elementsEqual("  éupdated|wholeafter  ".utf16))
    case .deleted, .deletedAfterSelection, .deletedThenRepeated, .deletedThenNewUtterance:
      if preview == .deletedAfterSelection {
        view.setSelectedRanges([NSValue(range: deleteRange)], affinity: .downstream, stillSelecting: false)
      }
      view.insertText("", replacementRange: deleteRange)
      try #require(view.string == "  before|after  ")
      view.setSelectedRanges([NSValue(range: speechPosition)], affinity: .downstream, stillSelecting: false)
    default:
      break
    }

    engine.onStop = { [weak engine] in
      await Task.yield()
      switch preview {
      case .noFinal:
        break
      case .previewWithoutFinalBeforeNewUtterance:
        engine?.delegate?.voiceInputDidAdvancePastPreview()
        engine?.delegate?.voiceInput(didFinalize: " next")
      case .previewWithoutFinalBeforeEmptyUtterance:
        engine?.delegate?.voiceInputDidAdvancePastPreview()
        engine?.delegate?.voiceInput(didFinalize: "")
      case .deletedThenNewUtterance:
        engine?.delegate?.voiceInputDidAdvancePastPreview()
        engine?.delegate?.voiceInput(didFinalize: "whole phrase")
      case .deletedThenRepeated:
        engine?.delegate?.voiceInput(didFinalize: "whole phrase")
        engine?.delegate?.voiceInput(didFinalize: "whole phrase")
      default:
        engine?.delegate?.voiceInput(didFinalize: "whole phrase")
      }
    }
    await ctx.controller.confirm()?.value

    let expected = switch preview {
    case .deleted, .deletedAfterSelection, .deletedThenRepeated, .deletedThenNewUtterance: "before|after"
    case .noFinal, .previewWithoutFinalBeforeEmptyUtterance: "before|wholeafter"
    case .previewWithoutFinalBeforeNewUtterance: "before|whole nextafter"
    case .locallyFinalized: "updated|wholeafter"
    case .locallyFinalizedWithUnicodeReplacement: "éupdated|wholeafter"
    default: "before|replacementafter"
    }
    #expect(ctx.paster.pastedTexts == ["processed: \(expected)"])
    #expect(!ctx.appState.isInputPanelVisible)
  }

  @Test func autoRunStopKeepsPromptSpeechOutOfBody() async throws {
    let engine = MockVoiceInputEngine()
    let ctx = makeController(makeEngine: { engine })
    let script = Script(name: "Identity", scriptPath: "cat")
    ctx.appState.settings.script.scripts = [script]
    ctx.appState.settings.script.autoRunScriptId = script.id
    ctx.controller.showPanel()
    await Task.yield()
    let view = try #require(findVoiceInputTextView(in: ctx.controller))
    view.insertText("body", replacementRange: NSRange(location: 0, length: 0))
    ctx.controller.voiceCoordinator.currentVoiceTarget = .prompt
    engine.delegate?.voiceInput(didUpdateVolatile: "prompt")
    #expect(ctx.appState.volatilePromptText == "prompt")
    ctx.controller.cancelPrompt()
    engine.onStop = { [weak engine] in
      engine?.delegate?.voiceInput(didFinalize: "prompt speech")
    }

    await ctx.controller.confirm()?.value

    #expect(ctx.paster.pastedTexts == ["body"])
  }

  enum PreviewReplacement: CaseIterable {
    case insideSpeech, acrossBoundary, thenDeleted, autoRemovedPreviewBeforeTyping
  }

  @Test(arguments: PreviewReplacement.allCases)
  func autoRunKeepsReplacementOfLocallyFinalizedSpeech(replacement: PreviewReplacement) async throws {
    let engine = MockVoiceInputEngine()
    let ctx = makeController(makeEngine: { engine })
    let script = Script(name: "Prefix", scriptPath: "printf 'processed: '; cat")
    ctx.appState.settings.script.scripts = [script]
    ctx.appState.settings.script.autoRunScriptId = script.id
    ctx.appState.settings.replacement.isAutoReplacementEnabled = true
    ctx.appState.settings.replacement.addReplacementRule(
      ReplacementRule(pattern: "!before", replacement: "updated"))
    let rule: ReplacementRule = switch replacement {
    case .acrossBoundary:
      ReplacementRule(pattern: "updated|wholeafter", replacement: "preview")
    case .autoRemovedPreviewBeforeTyping:
      ReplacementRule(pattern: "whole", replacement: "")
    case .insideSpeech, .thenDeleted:
      ReplacementRule(pattern: "whole", replacement: "entire")
    }
    ctx.appState.settings.replacement.addReplacementRule(rule)
    ctx.controller.showPanel()
    await Task.yield()
    let view = try #require(findVoiceInputTextView(in: ctx.controller))
    view.insertText("before|after", replacementRange: NSRange(location: 0, length: 0))
    view.setSelectedRanges(
      [NSValue(range: NSRange(location: 7, length: 0))], affinity: .downstream, stillSelecting: false)
    engine.delegate?.voiceInput(didUpdateVolatile: "whole")
    try #require(view.string == "before|wholeafter")
    view.insertText("!", replacementRange: NSRange(location: 0, length: 0))

    switch replacement {
    case .insideSpeech, .thenDeleted:
      try #require(view.string == "updated|entireafter")
    case .acrossBoundary:
      try #require(view.string == "preview")
    case .autoRemovedPreviewBeforeTyping:
      try #require(view.string == "updated|after")
      view.insertText("@", replacementRange: NSRange(location: 8, length: 0))
    }
    if replacement == .thenDeleted {
      view.insertText("", replacementRange: NSRange(location: 8, length: 6))
    }

    let expected = switch replacement {
    case .insideSpeech: "updated|entireafter"
    case .acrossBoundary: "preview"
    case .thenDeleted: "updated|after"
    case .autoRemovedPreviewBeforeTyping: "updated|@after"
    }
    try #require(view.string == expected)
    engine.onStop = { [weak engine] in
      engine?.delegate?.voiceInput(didFinalize: "whole phrase")
      engine?.delegate?.voiceInputDidAdvancePastPreview()
      engine?.delegate?.voiceInput(didFinalize: "next utterance")
    }
    let confirmation = try #require(ctx.controller.confirm())
    await confirmation.value

    #expect(ctx.paster.pastedTexts == ["processed: \(expected)"])
  }

  @Test func confirmWithAutoRunScriptKeepsMarkedJapaneseText() async throws {
    let scriptPath = try makeScript("printf 'processed: '; cat")
    let script = Script(name: "Prefix", scriptPath: scriptPath)
    let ctx = makeController()
    ctx.appState.settings.script.scripts = [script]
    ctx.appState.settings.script.autoRunScriptId = script.id
    ctx.controller.showPanel()
    await Task.yield()
    let textView = try #require(findVoiceInputTextView(in: ctx.controller))
    textView.setMarkedText(
      "こんにちは",
      selectedRange: NSRange(location: 5, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0)
    )
    #expect(textView.hasMarkedText())

    await ctx.controller.confirm()?.value

    #expect(ctx.paster.pastedTexts == ["processed: こんにちは"])
    #expect(!ctx.appState.isInputPanelVisible)
  }

  @Test(arguments: [true, false])
  func confirmWithAutoRunScriptHonorsAutoReplacement(isAutomatic: Bool) async throws {
    let scriptPath = try makeScript("tr a-z A-Z")
    let script = Script(name: "Upper", scriptPath: scriptPath)
    let paster = MockPaster()
    let ctx = makeController(paster: paster)

    ctx.appState.settings.script.scripts = [script]
    ctx.appState.settings.script.autoRunScriptId = script.id

    ctx.appState.settings.replacement.isAutoReplacementEnabled = isAutomatic
    ctx.appState.settings.replacement.addReplacementRule(
      ReplacementRule(pattern: "hello", replacement: "bye"))
    ctx.controller.showPanel()
    ctx.appState.setInputText("  hello\n")

    await ctx.controller.confirm()?.value

    let expected = isAutomatic ? "BYE" : "HELLO"
    #expect(paster.pastedTexts == [expected])
    #expect(ctx.appState.isInputPanelVisible == false)
    #expect(ctx.historyStore.entries.count == 1)
    #expect(ctx.historyStore.entries[0].text == expected)
    #expect(ctx.appState.lastContent == expected)
    #expect(ctx.appState.scriptUndoText == nil)
  }

  @Test func childHeldPipeTimeoutRestoresAutoRunFallbackAndAllowsEditing() async throws {
    let ctx = makeController()
    ctx.appState.settings.script.scriptTimeout = 0.2
    let script = Script(name: "Pipe holder", scriptPath: "sleep 2 & printf done")
    ctx.appState.settings.script.scripts = [script]
    ctx.appState.settings.script.autoRunScriptId = script.id
    ctx.controller.showPanel()
    ctx.appState.setInputText("  original  ")
    await ctx.controller.confirm()?.value
    #expect(ctx.appState.inputText == "original")
    #expect(ctx.appState.errorMessage != nil)
    #expect(ctx.appState.isInputPanelVisible)
    #expect(!ctx.appState.inputPanel.isRunningScript)
    #expect(ctx.paster.pastedTexts.isEmpty)
    let textView = try #require(findVoiceInputTextView(in: ctx.controller))
    textView.insertText(
      "edited", replacementRange: NSRange(location: 0, length: textView.string.utf16.count))
    #expect(ctx.appState.inputText == "edited")
    let success = Script(name: "Uppercase", scriptPath: "tr a-z A-Z")
    ctx.appState.settings.script.scripts = [success]
    ctx.appState.settings.script.autoRunScriptId = success.id
    await ctx.controller.confirm()?.value
    #expect(ctx.paster.pastedTexts == ["EDITED"])
    #expect(!ctx.appState.isInputPanelVisible)
  }

  @Test func confirmAutoRunScriptError() async throws {
    let scriptPath = try makeScript("exit 1")
    let script = Script(name: "Fail", scriptPath: scriptPath)
    let paster = MockPaster()
    let ctx = makeController(paster: paster)

    ctx.appState.settings.script.scripts = [script]
    ctx.appState.settings.script.autoRunScriptId = script.id

    ctx.controller.showPanel()
    ctx.appState.setInputText("hello")
    ctx.appState.offerScriptUndo(restoring: "before")

    await ctx.controller.confirm()?.value

    #expect(ctx.appState.isInputPanelVisible == true)
    #expect(ctx.appState.errorMessage != nil)
    #expect(paster.pastedTexts.isEmpty)
    #expect(ctx.appState.lastContent == nil)
    #expect(ctx.appState.inputText == "hello")
    #expect(ctx.appState.scriptUndoText == nil)
  }

  @Test func confirmAutoRunScriptEmptyOutput() async throws {
    let scriptPath = try makeScript("printf ''")
    let script = Script(name: "Empty", scriptPath: scriptPath)
    let paster = MockPaster()
    let ctx = makeController(paster: paster)

    ctx.appState.settings.script.scripts = [script]
    ctx.appState.settings.script.autoRunScriptId = script.id

    ctx.controller.showPanel()
    ctx.appState.setInputText("hello")

    await ctx.controller.confirm()?.value

    #expect(ctx.appState.isInputPanelVisible == true)
    #expect(ctx.appState.errorMessage?.contains("Empty") == true)
    #expect(paster.pastedTexts.isEmpty)
    #expect(ctx.appState.lastContent == nil)
    #expect(ctx.appState.inputText == "hello")
  }

  @Test(arguments: [(" \t\n", false), (" \toutput\n\n", true)])
  func autoRunPastesExactOutputAndRecordsVisibleText(expected: String, recordsHistory: Bool) async throws {
    let script = Script(name: "Output", scriptPath: "printf '%s' '\(expected)'")
    let ctx = makeController()
    ctx.appState.settings.voiceInput.isVoiceInputEnabled = false
    ctx.appState.settings.script.scripts = [script]
    ctx.appState.settings.script.autoRunScriptId = script.id
    ctx.controller.showPanel()
    ctx.appState.setInputText("draft")

    await ctx.controller.confirm()?.value

    #expect(ctx.paster.pastedTexts == [expected])
    #expect(ctx.historyStore.entries.map(\.text) == (recordsHistory ? [expected] : []))
    #expect(ctx.appState.errorMessage == nil)
  }

  @Test(arguments: [(" \tbody\n\n", false, true), (" \tbody\n\n", true, true), (" \t\n", false, false)])
  func manualOutputPastesExactlyUntilEdited(
    output: String, editBeforeConfirm: Bool, recordsHistory: Bool
  ) async throws {
    let shortcut = try #require(ShortcutKey(modifiers: [.control], character: "u"))
    let script = Script(name: "Output", scriptPath: "printf '%s' '\(output)'", shortcutKey: shortcut)
    let ctx = makeController()
    ctx.appState.settings.voiceInput.isVoiceInputEnabled = false
    ctx.appState.settings.script.scripts = [script]
    ctx.controller.showPanel()
    await Task.yield()
    let editor = try #require(findVoiceInputTextView(in: ctx.controller))
    editor.insertText("draft", replacementRange: editor.selectedRange())

    try #require(ctx.controller.panel.onShortcutKey?(shortcut) == true)
    await ctx.controller.shortcutScriptTask?.value
    #expect(editor.string == output)
    #expect(ctx.appState.inputText == output)
    if editBeforeConfirm {
      editor.insertText(" edited \n", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
    } else {
      ctx.paster.errorToThrow = ClipboardPasterError.failedToCreateCGEvent
      await ctx.controller.confirm()?.value
      #expect(ctx.appState.inputText == output)
      #expect(ctx.appState.errorMessage != nil)
      ctx.paster.errorToThrow = nil
    }

    await ctx.controller.confirm()?.value

    let expected = editBeforeConfirm ? "edited" : output
    #expect(ctx.paster.pastedTexts.last == expected)
    #expect(ctx.historyStore.entries.map(\.text) == (recordsHistory ? [expected] : []))
    #expect(ctx.appState.errorMessage == nil)
  }

  @Test(arguments: [(" \t\n", false), (" \tbody\n\n", false), (" \tbody\n\n", true)])
  func successiveManualRunsReceiveExactOutputAndUndoRestoresIt(
    output: String, editsAfterUndo: Bool
  ) async throws {
    let firstShortcut = try #require(ShortcutKey(modifiers: [.control], character: "u"))
    let secondShortcut = try #require(ShortcutKey(modifiers: [.control], character: "i"))
    let first = Script(name: "First", scriptPath: "printf '%s' '\(output)'", shortcutKey: firstShortcut)
    let second = Script(name: "Wrap", scriptPath: "printf '['; cat; printf ']'", shortcutKey: secondShortcut)
    let ctx = makeController()
    ctx.appState.settings.voiceInput.isVoiceInputEnabled = false
    ctx.appState.settings.script.scripts = [first, second]
    ctx.appState.settings.replacement.isAutoReplacementEnabled = true
    ctx.appState.settings.replacement.replacementRules = [
      ReplacementRule(pattern: "body", replacement: "replaced")
    ]
    ctx.controller.showPanel()
    await Task.yield()
    let editor = try #require(findVoiceInputTextView(in: ctx.controller))
    editor.insertText("draft", replacementRange: editor.selectedRange())

    try #require(ctx.controller.panel.onShortcutKey?(firstShortcut) == true)
    await ctx.controller.shortcutScriptTask?.value
    #expect(editor.string == output)

    try #require(ctx.controller.panel.onShortcutKey?(secondShortcut) == true)
    await ctx.controller.shortcutScriptTask?.value
    #expect(editor.string == "[\(output)]")

    ctx.controller.undoLastScript()
    #expect(editor.string == output)
    #expect(ctx.appState.inputText == output)
    #expect(ctx.appState.scriptUndoText == nil)

    if editsAfterUndo {
      editor.insertText(
        " body edited \n", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
    }
    let confirmation = try #require(ctx.controller.confirm())
    await confirmation.value

    #expect(ctx.paster.pastedTexts == [editsAfterUndo ? "replaced edited" : output])
  }

  @Test func cancelDuringAutoRun() async throws {
    let scriptPath = try makeScript("sleep 0.5 && echo done")
    let script = Script(name: "Slow", scriptPath: scriptPath)
    let paster = MockPaster()
    let ctx = makeController(paster: paster)

    ctx.appState.settings.script.scripts = [script]
    ctx.appState.settings.script.autoRunScriptId = script.id

    ctx.controller.showPanel()
    ctx.appState.setInputText("hello")

    let confirmTask = try #require(ctx.controller.confirm())
    await Task.yield()

    ctx.controller.cancel()

    await confirmTask.value

    #expect(ctx.appState.isInputPanelVisible == false)
    #expect(paster.pastedTexts.isEmpty)
  }

  @Test func autoRunShortcutPriority() {
    let ctx = makeController()
    let ctrlA = ShortcutKey(modifiers: [.control], character: "a")!
    ctx.appState.settings.script.autoRunShortcutKey = ctrlA
    ctx.appState.settings.voiceInput.voiceInputShortcutKey = ctrlA
    ctx.appState.settings.replacement.replacementShortcutKey = ctrlA
    ctx.appState.settings.replacement.addReplacementRule(
      ReplacementRule(pattern: "hello", replacement: "bye")
    )
    let script = Script(name: "A", scriptPath: "/bin/echo")
    ctx.appState.settings.script.scripts = [script]

    ctx.controller.showPanel()
    ctx.appState.setInputText("hello")

    let handled = ctx.controller.panel.onShortcutKey?(ctrlA)

    #expect(handled == true)
    #expect(ctx.appState.settings.script.autoRunScriptId == script.id)
    #expect(ctx.appState.inputText == "hello")
    #expect(ctx.appState.settings.voiceInput.isVoiceInputEnabled)
  }

  @Test func replacementAndScriptTakePriorityOverVoiceShortcut() async throws {
    let ctx = makeController()
    let key = ShortcutKey(modifiers: [.control], character: "v")!
    ctx.appState.settings.voiceInput.voiceInputShortcutKey = key
    ctx.appState.settings.replacement.replacementShortcutKey = key
    ctx.appState.settings.replacement.addReplacementRule(
      ReplacementRule(pattern: "hello", replacement: "bye")
    )
    ctx.controller.showPanel()
    ctx.appState.setInputText("hello")
    findVoiceInputTextView(in: ctx.controller)?.replaceText("hello", selecting: NSRange(location: 0, length: 0))
    #expect(ctx.controller.panel.onShortcutKey?(key) == true)
    #expect(ctx.appState.inputText == "bye")
    #expect(ctx.appState.settings.voiceInput.isVoiceInputEnabled)

    ctx.appState.settings.replacement.replacementRules = []
    let scriptPath = try makeScript("printf '%s' 'script output'")
    ctx.appState.settings.script.scripts = [
      Script(name: "Voice Collision", scriptPath: scriptPath, shortcutKey: key)
    ]
    #expect(ctx.controller.panel.onShortcutKey?(key) == true)
    await ctx.controller.shortcutScriptTask?.value
    #expect(ctx.appState.inputText == "script output")
    #expect(ctx.appState.settings.voiceInput.isVoiceInputEnabled)
  }
}

extension InputPanelControllerTests {
  @Test(arguments: [true, false])
  func builtinEditAndUndoRetryStoppedVoiceInput(recoverOnUndo: Bool) async throws {
    let engine = MockRestartableVoiceInputEngine()
    let ctx = makeController(makeEngine: { engine })
    let shortcut = try #require(ShortcutKey(modifiers: [.control], character: "q"))
    let quote = try #require(BuiltinScript(feature: .blockQuote))
    ctx.appState.settings.script.scripts = [
      Script(id: UUID(), builtin: quote, shortcutKey: shortcut)
    ]
    ctx.controller.showPanel()
    let editor = try #require(findVoiceInputTextView(in: ctx.controller))
    editor.insertText("draft", replacementRange: editor.selectedRange())
    await ctx.controller.voiceCoordinator.restartTranscriberTask?.value

    engine.emitError(.recognitionEnded)
    engine.restartPreparationError = .recognitionEnded
    let errorMessage = try #require(ctx.appState.errorMessage)
    let beforeEdit = engine.restartTranscriberCallCount
    engine.onRestart = { #expect(ctx.appState.errorMessage == errorMessage) }
    defer { engine.onRestart = nil }

    try #require(ctx.controller.panel.onShortcutKey?(shortcut) == true)
    await ctx.controller.shortcutScriptTask?.value
    await ctx.controller.voiceCoordinator.restartTranscriberTask?.value
    #expect(ctx.appState.inputText == "> draft")
    #expect(engine.restartTranscriberCallCount == beforeEdit + 1)
    #expect(ctx.appState.errorMessage == errorMessage)

    engine.restartPreparationError = recoverOnUndo ? nil : .recognitionEnded
    ctx.controller.undoLastScript()
    await ctx.controller.voiceCoordinator.restartTranscriberTask?.value
    #expect(ctx.appState.inputText == "draft")
    #expect(engine.restartTranscriberCallCount == beforeEdit + 2)
    #expect(ctx.appState.errorMessage == (recoverOnUndo ? nil : errorMessage))
    if recoverOnUndo {
      #expect(engine.state == .listening)
      engine.delegate?.voiceInput(didFinalize: " voice")
      #expect(ctx.appState.inputText == "draft voice")
    }
  }
}
