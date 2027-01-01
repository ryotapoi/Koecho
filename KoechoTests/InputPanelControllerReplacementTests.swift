import AppKit
import Foundation
import KoechoCore
import KoechoPlatform
import Testing

@testable import Koecho

extension InputPanelControllerTests {
  @Test(arguments: [true, false])
  func confirmHonorsAutoReplacement(isAutomatic: Bool) async {
    let paster = MockPaster()
    let ctx = makeController(paster: paster)

    ctx.appState.settings.replacement.addReplacementRule(
      ReplacementRule(pattern: "hello", replacement: "bye")
    )

    ctx.controller.showPanel()
    ctx.appState.settings.replacement.isAutoReplacementEnabled = isAutomatic
    ctx.appState.setInputText("  hello world\n")

    await ctx.controller.confirm()?.value

    let expected = isAutomatic ? "bye world" : "hello world"
    #expect(paster.pastedTexts == [expected])
    #expect(ctx.historyStore.entries.map(\.text) == [expected])
  }

  @Test(arguments: [true, false])
  func confirmWithDeletionRuleHonorsAutoReplacement(isAutomatic: Bool) async {
    let paster = MockPaster()
    let ctx = makeController(paster: paster)

    ctx.appState.settings.replacement.addReplacementRule(
      ReplacementRule(pattern: ".*", replacement: "", usesRegularExpression: true)
    )

    ctx.controller.showPanel()
    ctx.appState.settings.replacement.isAutoReplacementEnabled = isAutomatic
    ctx.appState.setInputText("hello")

    await ctx.controller.confirm()?.value

    #expect(paster.pastedTexts == (isAutomatic ? [] : ["hello"]))
    #expect(ctx.appState.isInputPanelVisible == false)
    #expect(paster.restoreClipboardCallCount == (isAutomatic ? 1 : 0))
  }

  @Test func confirmPreservesRemainingAndGeneratedManualCandidates() async throws {
    let ctx = makeController()
    ctx.appState.settings.replacement.isAutoReplacementEnabled = false
    ctx.appState.settings.replacement.replacementRules = [
      ReplacementRule(pattern: "a", replacement: "long"),
      ReplacementRule(pattern: "long", replacement: "x")]
    ctx.controller.showPanel()
    let view = try #require(findVoiceInputTextView(in: ctx.controller))
    ctx.appState.setInputText("a a")
    view.replaceText("a a", selecting: NSRange(location: 0, length: 1))
    #expect(ctx.controller.panel.onShortcutKey?(
      ShortcutKey(modifiers: [.command], character: "r")!) == true)
    #expect(ctx.appState.inputText == "long a")

    await ctx.controller.confirm()?.value

    #expect(ctx.paster.pastedTexts == ["long a"])
    #expect(ctx.historyStore.entries.map(\.text) == ["long a"])
  }

  @Test func confirmPreservesFinalAndRemainingVolatileSpeechWhenAutomaticReplacementIsOff() async throws {
    let engine = MockVoiceInputEngine()
    let ctx = makeController(makeEngine: { engine })
    ctx.appState.settings.replacement.isAutoReplacementEnabled = false
    ctx.appState.settings.replacement.replacementRules = [
      ReplacementRule(pattern: "hello", replacement: "bye"),
      ReplacementRule(pattern: "world", replacement: "earth")]
    ctx.controller.showPanel()
    await Task.yield()
    _ = try #require(findVoiceInputTextView(in: ctx.controller))
    ctx.controller.voiceCoordinator.voiceInput(didFinalize: "hello")
    ctx.controller.voiceCoordinator.voiceInput(didUpdateVolatile: " world")

    await ctx.controller.confirm()?.value

    #expect(ctx.paster.pastedTexts == ["hello world"])
    #expect(ctx.historyStore.entries.map(\.text) == ["hello world"])
  }

  @Test(arguments: [false, true])
  func replacementShortcutsKeepTheBodyIntactWhilePromptIsOpen(replaceAll: Bool) async throws {
    let ctx = makeController()
    let panel = ctx.controller.panel
    ctx.appState.settings.voiceInput.isVoiceInputEnabled = false
    ctx.appState.settings.replacement.isAutoReplacementEnabled = false
    ctx.appState.settings.replacement.replacementRules = [
      ReplacementRule(pattern: "a", replacement: "long")
    ]
    ctx.controller.showPanel()
    let view = try #require(findVoiceInputTextView(in: ctx.controller))
    let text = "a a"
    let selection = NSRange(location: 0, length: 1)
    ctx.appState.setInputText(text)
    view.replaceText(text, selecting: selection)
    ctx.appState.advanceInputPanel(
      .showPrompt(Script(name: "Prompt", scriptPath: "cat", requiresPrompt: true)))

    func waitFor(_ condition: () -> Bool) async throws {
      let deadline = ContinuousClock.now + .seconds(2)
      while !condition(), ContinuousClock.now < deadline {
        panel.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(10))
      }
      try #require(condition())
    }

    try await waitFor { (panel.firstResponder as? NSTextView)?.isFieldEditor == true }
    let character = replaceAll ? "R" : "r"
    let event = try #require(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: replaceAll ? [.command, .shift] : [.command],
      timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: character,
      charactersIgnoringModifiers: character, isARepeat: false, keyCode: 15))
    #expect(panel.performKeyEquivalent(with: event))
    #expect(ctx.appState.inputText == text)
    #expect(view.string == text)
    #expect(view.selectedRange() == selection)

    ctx.controller.cancelPrompt()
    try await waitFor { panel.firstResponder === view }
    #expect(panel.performKeyEquivalent(with: event))
    let expectedText = replaceAll ? "long long" : "long a"
    #expect(ctx.appState.inputText == expectedText)
    #expect(view.string == expectedText)
    #expect(view.selectedRange() == NSRange(location: 0, length: 4))
  }

  @Test func candidateShortcutsNavigateAndReplaceAdjacentCandidates() throws {
    let ctx = makeController()
    let panel = ctx.controller.panel
    ctx.appState.settings.replacement.replacementRules = [
      ReplacementRule(pattern: "甲", replacement: "A"),
      ReplacementRule(pattern: "乙", replacement: "B"),
      ReplacementRule(pattern: "丙", replacement: "C"),
    ]
    ctx.controller.showPanel()
    let view = try #require(findVoiceInputTextView(in: ctx.controller))
    #expect(panel.makeFirstResponder(view))
    let text = "甲乙 丙"
    ctx.appState.setInputText(text)
    view.replaceText(text, selecting: NSRange(location: 0, length: 0))
    let next = ShortcutKey(modifiers: [.command], character: "g")!
    let previous = ShortcutKey(modifiers: [.command, .shift], character: "g")!
    let replace = ShortcutKey(modifiers: [.command], character: "r")!

    for (shortcut, location) in [(next, 1), (next, 3), (previous, 1), (previous, 0), (next, 1)] {
      #expect(panel.onShortcutKey?(shortcut) == true)
      #expect(view.selectedRange() == NSRange(location: location, length: 0))
      #expect(ctx.controller.voiceCoordinator.voiceInsertionPoint == location)
      #expect(view.string == text)
      #expect(ctx.appState.inputText == text)
    }
    #expect(panel.onShortcutKey?(replace) == true)
    #expect(ctx.appState.inputText == "甲B 丙")

    ctx.appState.setInputText(text)
    view.replaceText(text, selecting: NSRange(location: 0, length: 0))
    #expect(panel.onShortcutKey?(next) == true)
    #expect(view.selectedRange() == NSRange(location: 1, length: 0))
    view.setSelectedRange(NSRange(location: 1, length: 0))
    #expect(panel.onShortcutKey?(replace) == true)
    #expect(ctx.appState.inputText == "A乙 丙")
  }

  @Test func reconfiguredCandidateShortcutsApplyImmediately() throws {
    let ctx = makeController()
    let panel = ctx.controller.panel
    let settings = ctx.appState.settings.replacement
    settings.replacementRules = [ReplacementRule(pattern: "a", replacement: "b")]
    ctx.controller.showPanel()
    let view = try #require(findVoiceInputTextView(in: ctx.controller))
    #expect(panel.makeFirstResponder(view))
    ctx.appState.setInputText("a a")
    view.replaceText("a a", selecting: NSRange(location: 0, length: 1))
    let customNext = ShortcutKey(modifiers: [.control], character: "j")!
    settings.nextReplacementCandidateShortcutKey = customNext
    settings.previousReplacementCandidateShortcutKey = nil
    #expect(panel.onShortcutKey?(ShortcutKey(modifiers: [.command], character: "g")!) == false)
    #expect(panel.onShortcutKey?(ShortcutKey(modifiers: [.command, .shift], character: "g")!) == false)
    #expect(panel.onShortcutKey?(customNext) == true)
    #expect(view.selectedRange() == NSRange(location: 2, length: 0))
  }

  @Test func shortcutRAppliesReplacementRules() {
    let ctx = makeController()
    ctx.appState.settings.replacement.addReplacementRule(
      ReplacementRule(pattern: "えーと", replacement: "")
    )

    ctx.controller.showPanel()
    ctx.appState.setInputText("えーと天気")
    findVoiceInputTextView(in: ctx.controller)?.replaceText("えーと天気", selecting: NSRange(location: 1, length: 0))

    let handled = ctx.controller.panel.onShortcutKey?(
      ShortcutKey(modifiers: [.command], character: "r")!)

    #expect(handled == true)
    #expect(ctx.appState.inputText == "天気")
  }

  @Test func replacementShortcutUsesCurrentSelectionWithoutChaining() throws {
    let ctx = makeController()
    ctx.appState.settings.replacement.isAutoReplacementEnabled = false
    ctx.appState.settings.replacement.replacementRules = [
      ReplacementRule(pattern: "a", replacement: "long"),
      ReplacementRule(pattern: "long", replacement: "x")]
    ctx.controller.showPanel()
    let view = try #require(findVoiceInputTextView(in: ctx.controller))
    ctx.appState.setInputText("a aZ")
    view.replaceText("a aZ", selecting: NSRange(location: 1, length: 0))
    let key = ShortcutKey(modifiers: [.command], character: "r")!
    #expect(ctx.controller.panel.onShortcutKey?(key) == true)
    #expect(ctx.appState.inputText == "long aZ")
    view.setSelectedRange(NSRange(location: 0, length: 6))
    #expect(ctx.controller.panel.onShortcutKey?(key) == true)
    #expect(ctx.appState.inputText == "x longZ")
    ctx.appState.settings.replacement.replacementShortcutKey = nil
    #expect(ctx.controller.panel.onShortcutKey?(key) == false)
    #expect(ctx.appState.inputText == "x longZ")
  }

  @Test(arguments: [0, 1])
  func wholeDocumentShortcutIgnoresSelectionAndDoesNotChain(selectionLength: Int) throws {
    let ctx = makeController()
    ctx.appState.settings.replacement.replacementRules = [
      ReplacementRule(pattern: "a", replacement: "long"),
      ReplacementRule(pattern: "long", replacement: "x")]
    ctx.controller.showPanel()
    let view = try #require(findVoiceInputTextView(in: ctx.controller))
    ctx.appState.setInputText("a aZ")
    view.replaceText("a aZ", selecting: NSRange(location: 0, length: selectionLength))
    #expect(ctx.controller.panel.onShortcutKey?(ShortcutKey(modifiers: [.command, .shift], character: "r")!) == true)
    #expect(ctx.appState.inputText == "long longZ")
    #expect(view.string == "long longZ")
    #expect(view.selectedRange() == NSRange(location: 0, length: selectionLength * 4))
    ctx.appState.setInputText("a aZ")
    view.replaceText("a aZ", selecting: NSRange(location: 0, length: 4))
    #expect(ctx.controller.panel.onShortcutKey?(ShortcutKey(modifiers: [.command], character: "r")!) == true)
    #expect(ctx.appState.inputText == "long longZ")
  }

  @Test func wholeDocumentShortcutSupportsCustomDisabledAndLocalPriority() throws {
    let ctx = makeController()
    ctx.appState.settings.replacement.replacementRules = [ReplacementRule(pattern: "a", replacement: "long")]
    ctx.controller.showPanel()
    let view = try #require(findVoiceInputTextView(in: ctx.controller))
    let key = ShortcutKey(modifiers: [.control], character: "g")!
    ctx.appState.settings.replacement.replacementAllShortcutKey = key
    ctx.appState.setInputText("a aZ")
    view.replaceText("a aZ", selecting: NSRange(location: 0, length: 1))
    #expect(ctx.controller.panel.onShortcutKey?(ShortcutKey(modifiers: [.command, .shift], character: "r")!) == false)
    #expect(ctx.appState.inputText == "a aZ")
    #expect(ctx.controller.panel.onShortcutKey?(key) == true)
    #expect(ctx.appState.inputText == "long longZ")
    ctx.appState.settings.replacement.replacementAllShortcutKey = nil
    #expect(ctx.controller.panel.onShortcutKey?(key) == false)
    ctx.appState.settings.replacement.replacementAllShortcutKey = ShortcutKey(modifiers: [.command], character: "r")!
    ctx.appState.setInputText("a aZ")
    view.replaceText("a aZ", selecting: NSRange(location: 0, length: 1))
    #expect(ctx.controller.panel.onShortcutKey?(ShortcutKey(modifiers: [.command], character: "r")!) == true)
    #expect(ctx.appState.inputText == "long aZ")
  }

  @Test func wholeDocumentShortcutFallsThroughToScriptOnlyWhenRulesAreEmpty() async throws {
    let key = ShortcutKey(modifiers: [.command, .shift], character: "r")!
    let ctx = makeController()
    ctx.appState.settings.script.scripts = [Script(name: "All", scriptPath: try makeScript("printf '%s' 'script output'"), shortcutKey: key)]
    ctx.controller.showPanel()
    let view = try #require(findVoiceInputTextView(in: ctx.controller))
    ctx.appState.settings.replacement.replacementRules = [ReplacementRule(pattern: "a", replacement: "long")]
    ctx.appState.setInputText("a")
    view.replaceText("a", selecting: NSRange(location: 0, length: 0))
    #expect(ctx.controller.panel.onShortcutKey?(key) == true)
    #expect(ctx.appState.inputText == "long")
    #expect(ctx.controller.shortcutScriptTask == nil)
    ctx.appState.settings.replacement.replacementRules = []
    #expect(ctx.controller.panel.onShortcutKey?(key) == true)
    await ctx.controller.shortcutScriptTask?.value
    #expect(ctx.appState.inputText == "script output")
  }

  @Test func shortcutRFallsBackToScriptWhenNoRules() async throws {
    let scriptPath = try makeScript("printf '%s' 'script output'")
    let cmdR = ShortcutKey(modifiers: [.command], character: "r")!
    let script = Script(name: "R Script", scriptPath: scriptPath, shortcutKey: cmdR)
    let ctx = makeController()
    ctx.appState.settings.script.scripts = [script]

    ctx.controller.showPanel()
    ctx.appState.setInputText("original")

    let handled = ctx.controller.panel.onShortcutKey?(cmdR)

    #expect(handled == true)
    await ctx.controller.shortcutScriptTask?.value
    #expect(ctx.appState.inputText == "script output")
  }

  @Test func shortcutRTakesPriorityOverScript() async throws {
    let scriptPath = try makeScript("echo 'script output'")
    let cmdR = ShortcutKey(modifiers: [.command], character: "r")!
    let script = Script(name: "R Script", scriptPath: scriptPath, shortcutKey: cmdR)
    let ctx = makeController()
    ctx.appState.settings.script.scripts = [script]
    ctx.appState.settings.replacement.addReplacementRule(
      ReplacementRule(pattern: "えーと", replacement: "")
    )

    ctx.controller.showPanel()
    ctx.appState.setInputText("えーと天気")
    findVoiceInputTextView(in: ctx.controller)?.replaceText("えーと天気", selecting: NSRange(location: 1, length: 0))

    let handled = ctx.controller.panel.onShortcutKey?(cmdR)

    #expect(handled == true)
    #expect(ctx.appState.inputText == "天気")
  }

  @Test func customShortcutKeyAppliesReplacementRules() {
    let ctx = makeController()
    ctx.appState.settings.replacement.replacementShortcutKey = ShortcutKey(
      modifiers: [.control], character: "x")!
    ctx.appState.settings.replacement.addReplacementRule(
      ReplacementRule(pattern: "えーと", replacement: "")
    )

    ctx.controller.showPanel()
    ctx.appState.setInputText("えーと天気")
    findVoiceInputTextView(in: ctx.controller)?.replaceText("えーと天気", selecting: NSRange(location: 1, length: 0))

    let handledX = ctx.controller.panel.onShortcutKey?(
      ShortcutKey(modifiers: [.control], character: "x")!)
    #expect(handledX == true)
    #expect(ctx.appState.inputText == "天気")

    ctx.appState.setInputText("えーと天気")
    findVoiceInputTextView(in: ctx.controller)?.replaceText("えーと天気", selecting: NSRange(location: 1, length: 0))
    let handledR = ctx.controller.panel.onShortcutKey?(
      ShortcutKey(modifiers: [.command], character: "r")!)
    #expect(handledR == false)
  }

  @Test func nilShortcutKeyDisablesShortcut() async throws {
    let scriptPath = try makeScript("printf '%s' 'script output'")
    let cmdR = ShortcutKey(modifiers: [.command], character: "r")!
    let script = Script(name: "R Script", scriptPath: scriptPath, shortcutKey: cmdR)
    let ctx = makeController()
    ctx.appState.settings.script.scripts = [script]
    ctx.appState.settings.replacement.replacementShortcutKey = nil
    ctx.appState.settings.replacement.addReplacementRule(
      ReplacementRule(pattern: "えーと", replacement: "")
    )

    ctx.controller.showPanel()
    ctx.appState.setInputText("えーと天気")
    findVoiceInputTextView(in: ctx.controller)?.replaceText("えーと天気", selecting: NSRange(location: 1, length: 0))

    let handled = ctx.controller.panel.onShortcutKey?(cmdR)
    #expect(handled == true)
    await ctx.controller.shortcutScriptTask?.value
    #expect(ctx.appState.inputText == "script output")
  }

  @Test func autoReplacementDisabledDoesNotTrigger() {
    let ctx = makeController()
    ctx.appState.settings.replacement.isAutoReplacementEnabled = false
    ctx.appState.settings.replacement.addReplacementRule(
      ReplacementRule(pattern: "えーと", replacement: "")
    )

    ctx.controller.showPanel()
    ctx.controller.handleTextChanged("えーと天気")

    #expect(ctx.appState.inputText == "えーと天気")
  }

  @Test func autoReplacementAppliesMultipleInputs() {
    let ctx = makeController()
    ctx.appState.settings.replacement.isAutoReplacementEnabled = true
    ctx.appState.settings.replacement.addReplacementRule(
      ReplacementRule(pattern: "えーと", replacement: "")
    )

    ctx.controller.showPanel()
    ctx.controller.handleTextChanged("えーと天気")
    #expect(ctx.appState.inputText == "天気")

    ctx.controller.handleTextChanged("えーとこんにちは")
    #expect(ctx.appState.inputText == "こんにちは")
  }

  @Test func autoReplacementAppliesNormalizationOnlyChangesToEditorAndBody() throws {
    let ctx = makeController()
    let composed = "\u{00E9}"
    ctx.appState.settings.replacement.isAutoReplacementEnabled = true
    ctx.appState.settings.replacement.addReplacementRule(
      ReplacementRule(pattern: composed, replacement: "\u{0065}\u{0301}")
    )

    ctx.controller.showPanel()
    let view = try #require(findVoiceInputTextView(in: ctx.controller))
    view.insertText(composed, replacementRange: NSRange(location: 0, length: 0))

    let expectedCodeUnits: [UInt16] = [0x0065, 0x0301]
    #expect(Array(view.string.utf16) == expectedCodeUnits)
    #expect(Array(ctx.appState.inputText.utf16) == expectedCodeUnits)
  }

  @Test(arguments: [true, false])
  func keyboardEditAppliesAutomaticReplacementOnce(inserting: Bool) throws {
    let ctx = makeController()
    ctx.appState.settings.replacement.isAutoReplacementEnabled = true
    ctx.appState.settings.replacement.replacementRules = [
      ReplacementRule(pattern: "hello", replacement: "hello!")
    ]
    let view = try makeReplacementEditor(in: ctx)
    let original = inserting ? "hell" : "helxlo"
    ctx.appState.setInputText(original)
    view.replaceText(original, selecting: NSRange(location: inserting ? 4 : 3, length: inserting ? 0 : 1))

    if inserting {
      view.insertText("o", replacementRange: NSRange(location: NSNotFound, length: 0))
    } else {
      view.deleteBackward(nil)
    }

    #expect(view.string == "hello!")
    #expect(ctx.appState.inputText == "hello!")
  }

  enum CandidateInput: CaseIterable {
    case typing, compositionInsert, compositionUnmark
  }

  @Test(arguments: CandidateInput.allCases)
  func committedTextOffersManualReplacementCandidate(input: CandidateInput) throws {
    let ctx = makeController()
    ctx.appState.settings.replacement.isAutoReplacementEnabled = false
    ctx.appState.settings.replacement.replacementRules = [
      ReplacementRule(pattern: "hello", replacement: "bye")
    ]
    let view = try makeReplacementEditor(in: ctx)
    switch input {
    case .typing:
      view.insertText("hell", replacementRange: NSRange(location: 0, length: 0))
      view.insertText("o", replacementRange: NSRange(location: 4, length: 0))
    case .compositionInsert, .compositionUnmark:
      let marked = input == .compositionInsert ? "hell" : "hello"
      view.setMarkedText(
        marked, selectedRange: NSRange(location: marked.utf16.count, length: 0),
        replacementRange: NSRange(location: NSNotFound, length: 0))
      try #require(view.hasMarkedText())
      if input == .compositionInsert {
        view.insertText("hello", replacementRange: NSRange(location: NSNotFound, length: 0))
      } else {
        view.unmarkText()
      }
    }

    #expect(!view.hasMarkedText())
    #expect(view.string == "hello")
    #expect(ctx.appState.inputText == "hello")

    let manager = try #require(view.layoutManager)
    let container = try #require(view.textContainer)
    manager.ensureLayout(for: container)
    let glyph = manager.glyphRange(forCharacterRange: NSRange(location: 0, length: 1), actualCharacterRange: nil)
    let rect = manager.boundingRect(forGlyphRange: glyph, in: container)
    let point = view.convert(NSPoint(
      x: rect.midX + view.textContainerOrigin.x, y: rect.midY + view.textContainerOrigin.y), to: nil)
    let event = try #require(NSEvent.mouseEvent(
      with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 0,
      windowNumber: ctx.controller.panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
    let menu = try #require(view.menu(for: event))
    let replace = try #require(menu.items.first { $0.title == String(localized: "Replace This Occurrence") })
    _ = NSApp.sendAction(try #require(replace.action), to: replace.target, from: replace)

    #expect(view.string == "bye")
    #expect(ctx.appState.inputText == "bye")
  }

  @Test(arguments: [true, false])
  func committingCompositionAppliesReplacementOnce(inserting: Bool) throws {
    let ctx = makeController()
    ctx.appState.settings.replacement.isAutoReplacementEnabled = true
    ctx.appState.settings.replacement.replacementRules = [
      ReplacementRule(pattern: "hello", replacement: "hello!")
    ]
    let view = try makeReplacementEditor(in: ctx)
    let marked = inserting ? "hell" : "hello"
    view.setMarkedText(
      marked, selectedRange: NSRange(location: marked.utf16.count, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    try #require(view.hasMarkedText())
    #expect(view.string == marked)
    #expect(ctx.appState.inputText.isEmpty)

    if inserting {
      view.insertText("hello", replacementRange: NSRange(location: NSNotFound, length: 0))
    } else {
      view.unmarkText()
    }

    #expect(!view.hasMarkedText())
    #expect(view.string == "hello!")
    #expect(ctx.appState.inputText == "hello!")
  }

  @Test func speechAfterCompositionAppliesAutomaticReplacementOnce() throws {
    let engine = MockVoiceInputEngine()
    let ctx = makeController(makeEngine: { engine })
    ctx.appState.settings.replacement.isAutoReplacementEnabled = true
    ctx.appState.settings.replacement.replacementRules = [
      ReplacementRule(pattern: "かな", replacement: "仮名"),
      ReplacementRule(pattern: "音声", replacement: "音声?")
    ]
    let view = try makeReplacementEditor(in: ctx)
    view.setMarkedText(
      "かな", selectedRange: NSRange(location: 2, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    try #require(view.hasMarkedText())

    engine.emitVolatile("途中")
    #expect(!view.hasMarkedText())
    #expect(view.string == "かな途中")
    #expect(ctx.appState.inputText == "かな")

    engine.emitFinal("音声")
    #expect(view.string == "仮名音声?")
    #expect(ctx.appState.inputText == "仮名音声?")
  }

  @Test func speechFinalAppliesAutomaticReplacementOnce() throws {
    let engine = MockVoiceInputEngine()
    let ctx = makeController(makeEngine: { engine })
    ctx.appState.settings.replacement.isAutoReplacementEnabled = true
    ctx.appState.settings.replacement.replacementRules = [
      ReplacementRule(pattern: "音声", replacement: "音声?")
    ]
    let view = try makeReplacementEditor(in: ctx)

    engine.delegate?.voiceInput(didFinalize: "音声")

    #expect(view.string == "音声?")
    #expect(ctx.appState.inputText == "音声?")
  }

  private func makeReplacementEditor(in ctx: TestContext) throws -> VoiceInputTextView {
    try #require(ctx.appState.advanceInputPanel(.openWithHotkey(UUID())) != nil)
    ctx.controller.panel.contentView?.layoutSubtreeIfNeeded()
    return try #require(findVoiceInputTextView(in: ctx.controller))
  }
}
