import AppKit
import Foundation
import KoechoCore
import KoechoPlatform
import SwiftUI
import Testing

@testable import Koecho

enum CompositionInputEntry: CaseIterable, Sendable {
  case replacement, scriptOutput, editorLock, pasteFailure, manualConfirm
}

extension InputPanelControllerTests {
  @Test(arguments: [true, false])
  func restartingVoiceShowsPreparationOnlyWhenTheBodyIsEmpty(composing: Bool) async throws {
    let engine = MockRestartableVoiceInputEngine()
    let ctx = makeController(makeEngine: { engine })
    ctx.appState.settings.voiceInput.isVoiceInputEnabled = true
    ctx.controller.showPanel()
    await Task.yield()
    let editor = try #require(findVoiceInputTextView(in: ctx.controller))
    let host = try #require(ctx.controller.panel.contentView as? NSHostingView<InputPanelContent>)

    if !composing {
      editor.insertText("a", replacementRange: editor.selectedRange())
    }
    engine.delegate?.voiceInputDidReceiveFirstSound()
    try #require(!host.rootView.toolbar(availableWidth: 350).isAwaitingFirstSound)
    var observedPreparation: [Bool] = []
    engine.onRestart = {
      observedPreparation.append(host.rootView.toolbar(availableWidth: 350).isAwaitingFirstSound)
    }

    if composing {
      editor.setMarkedText(
        "かな", selectedRange: NSRange(location: 2, length: 0),
        replacementRange: NSRange(location: NSNotFound, length: 0))
    } else {
      editor.insertText("", replacementRange: NSRange(location: 0, length: 1))
    }
    let restart = try #require(ctx.controller.voiceCoordinator.restartTranscriberTask)
    await restart.value

    #expect(editor.string == (composing ? "かな" : ""))
    #expect(editor.hasMarkedText() == composing)
    #expect(ctx.appState.inputText.isEmpty)
    #expect(observedPreparation == [!composing])
    #expect(host.rootView.toolbar(availableWidth: 350).isAwaitingFirstSound == !composing)
  }

  @Test(arguments: [true, false])
  func bodySpeechCommitsCompositionAtTheCurrentCaret(previewFirst: Bool) async throws {
    let engine = MockRestartableVoiceInputEngine()
    let ctx = makeController(makeEngine: { engine })
    ctx.appState.settings.voiceInput.isVoiceInputEnabled = true
    ctx.controller.showPanel()
    await Task.yield()
    let view = try #require(findVoiceInputTextView(in: ctx.controller))
    view.insertText("前🙂｜後", replacementRange: NSRange(location: 0, length: 0))
    view.setMarkedText(
      "かな", selectedRange: NSRange(location: 2, length: 0),
      replacementRange: NSRange(location: 3, length: 0))
    await ctx.controller.voiceCoordinator.restartTranscriberTask?.value
    let session = engine.recognitionSessionID
    try #require(view.hasMarkedText())
    try #require(ctx.appState.inputText == "前🙂｜後")

    if previewFirst {
      engine.delegate?.voiceInput(didUpdateVolatile: "途中")
      #expect(!view.hasMarkedText())
      #expect(!ctx.appState.hasMarkedInputText)
      #expect(view.string == "前🙂かな途中｜後")
      #expect(ctx.appState.inputText == "前🙂かな｜後")
      await ctx.controller.voiceCoordinator.restartTranscriberTask?.value
      #expect(engine.recognitionSessionID == session)

      engine.delegate?.voiceInput(didUpdateVolatile: "次の途中")
      #expect(view.string == "前🙂かな次の途中｜後")
    }
    engine.delegate?.voiceInput(didFinalize: "音声")
    #expect(!view.hasMarkedText())
    #expect(!ctx.appState.hasMarkedInputText)
    #expect(view.string == "前🙂かな音声｜後")
    #expect(ctx.appState.inputText == "前🙂かな音声｜後")
    await ctx.controller.voiceCoordinator.restartTranscriberTask?.value
    #expect(engine.recognitionSessionID == session)
  }

  @Test func emptyBodyResultsAndPromptSpeechLeaveBodyCompositionActive() throws {
    let engine = MockVoiceInputEngine()
    let ctx = makeController(makeEngine: { engine })
    ctx.controller.showPanel()
    let view = try #require(findVoiceInputTextView(in: ctx.controller))
    view.setMarkedText(
      "かな", selectedRange: NSRange(location: 2, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    let markedRange = view.markedRange()
    try #require(view.hasMarkedText())

    engine.emitVolatile("")
    #expect(view.markedRange() == markedRange)
    engine.emitFinal("")
    #expect(view.markedRange() == markedRange)

    ctx.controller.voiceCoordinator.currentVoiceTarget = .prompt
    engine.emitVolatile("途中")
    #expect(ctx.appState.volatilePromptText == "途中")
    #expect(view.markedRange() == markedRange)
    engine.emitFinal("音声")
    #expect(ctx.appState.promptText == "音声")
    #expect(view.markedRange() == markedRange)
    #expect(view.string == "かな")
    #expect(ctx.appState.inputText.isEmpty)
  }

  @Test(arguments: CompositionInputEntry.allCases)
  func compositionSurvivesInputEntry(_ entry: CompositionInputEntry) async throws {
    let engine = MockVoiceInputEngine()
    let ctx = makeController(makeEngine: { engine })
    let scriptKey = try #require(ShortcutKey(modifiers: [.control], character: "i"))
    let script = Script(name: "Uppercase", scriptPath: "tr a-z A-Z", shortcutKey: scriptKey)
    if entry == .scriptOutput || entry == .pasteFailure {
      ctx.appState.settings.script.scripts = [script]
    }
    if entry == .pasteFailure {
      ctx.appState.settings.script.autoRunScriptId = script.id
      ctx.paster.errorToThrow = ClipboardPasterError.failedToCreateCGEvent
    }

    ctx.controller.showPanel()
    let view = try #require(findVoiceInputTextView(in: ctx.controller))
    if entry == .editorLock {
      try #require(ctx.controller.panel.makeFirstResponder(view))
    }
    view.insertText("draft｜後", replacementRange: NSRange(location: 0, length: 0))
    view.setMarkedText(
      "かな", selectedRange: NSRange(location: 2, length: 0),
      replacementRange: NSRange(location: 5, length: 0))
    try #require(view.hasMarkedText())
    try #require(view.string == "draftかな｜後")
    try #require(ctx.appState.inputText == "draft｜後")

    switch entry {
    case .replacement:
      ctx.appState.settings.replacement.isAutoReplacementEnabled = true
      ctx.appState.settings.replacement.replacementRules = [
        ReplacementRule(pattern: "かな", replacement: "かな!")
      ]
      view.unmarkText()
      #expect(view.string == "draftかな!｜後")
      #expect(ctx.appState.inputText == "draftかな!｜後")
    case .scriptOutput:
      try #require(ctx.controller.panel.onShortcutKey?(scriptKey) == true)
      let task = try #require(ctx.controller.shortcutScriptTask)
      await task.value
      #expect(view.string == "DRAFTかな｜後")
      #expect(ctx.appState.inputText == "DRAFTかな｜後")
      #expect(ctx.appState.scriptUndoText == "draftかな｜後")
    case .editorLock:
      try #require(view.isEditable)
      let manual = beginTestManualScript(in: ctx.appState)
      try #require(!ctx.appState.inputPanel.isEditing)
      let acceptsEdit = try #require(view.acceptsEdit)
      let appKitUnwindAfterRejectedEdits = 3
      var blockedCompositionEdits = 0
      view.acceptsEdit = { action in
        let accepted = acceptsEdit(action)
        if case .edit = action, !accepted, view.isEditable, view.hasMarkedText() {
          blockedCompositionEdits += 1
          return blockedCompositionEdits >= appKitUnwindAfterRejectedEdits
        }
        return accepted
      }
      defer { view.acceptsEdit = acceptsEdit }
      view.isEditable = false
      #expect(blockedCompositionEdits == 0)
      #expect(!view.isEditable)
      #expect(!view.hasMarkedText())
      view.insertText("追加", replacementRange: NSRange(location: NSNotFound, length: 0))
      #expect(view.string == "draftかな｜後")
      try #require(ctx.appState.advanceInputPanel(.finishManual(manual, output: view.string)) != nil)
      view.isEditable = true
      view.insertText("追記", replacementRange: NSRange(location: 9, length: 0))
      #expect(view.string == "draftかな｜後追記")
      #expect(ctx.appState.inputText == "draftかな｜後追記")
    case .pasteFailure:
      let task = try #require(ctx.controller.confirm())
      await task.value
      #expect(ctx.paster.pastedApplications.count == 1)
      #expect(ctx.paster.pastedTexts.isEmpty)
      #expect(ctx.appState.lastContent == "DRAFTかな｜後")
      #expect(ctx.appState.isInputPanelVisible)
      #expect(view.isEditable)
      #expect(view.string == "draftかな｜後")
      #expect(ctx.appState.inputText == "draftかな｜後")
    case .manualConfirm:
      let task = try #require(ctx.controller.confirm())
      await task.value
      #expect(!ctx.appState.isInputPanelVisible)
      #expect(ctx.paster.pastedTexts == ["draftかな｜後"])
    }
    #expect(!view.hasMarkedText())
  }
}
