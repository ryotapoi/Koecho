import Foundation
import KoechoCore
import KoechoPlatform

@MainActor
final class ScriptExecutionService {
  var textView: (any TextViewOperating)?
  var commitPromptComposition: (() -> Void)?

  private var runningTask: Task<ScriptRunnerResult, any Error>?

  private let appState: AppState
  private let makeScriptRunner: () -> ScriptRunner
  private let voiceCoordinator: VoiceInputCoordinator

  init(
    appState: AppState,
    makeScriptRunner: @escaping () -> ScriptRunner,
    voiceCoordinator: VoiceInputCoordinator
  ) {
    self.appState = appState
    self.makeScriptRunner = makeScriptRunner
    self.voiceCoordinator = voiceCoordinator
  }

  func execute(_ script: Script) async {
    guard appState.inputPanel.acceptsManual(script) else { return }
    if appState.advanceInputPanel(.showPrompt(script)) != nil {
      appState.clearEditingError()
      return
    }

    textView?.commitMarkedTextIfNeeded()
    commitPromptComposition?()
    if script.kind == .builtin {
      executeBuiltin(script)
      return
    }

    let action = InputPanelState.Action.startManual(
      id: UUID(), script: script, speechTarget: voiceCoordinator.currentVoiceTarget)
    guard case .manualStopping(let start) = appState.advanceInputPanel(action) else { return }
    if let textView, !textView.finalizedString.isEmpty {
      appState.setInputText(textView.finalizedString)
    }
    let bodyBeforeStopping = appState.inputText
    textView?.isEditable = false
    voiceCoordinator.prepareForPanelStop(retainPreview: true)
    appState.errorMessage = nil

    await voiceCoordinator.stopEngine()
    guard case .manualStopping(let stopped) = appState.inputPanel, stopped.id == start.id else { return }
    appState.promptText += voiceCoordinator.takeStoppedPromptSpeech() ?? appState.volatilePromptText
    appState.volatilePromptText = ""
    let body = collectBody(afterStoppingFrom: bodyBeforeStopping)
    let context = makeScriptContext(body: body.text, selection: body.selection, prompt: appState.promptText)
    guard case .manual(let job) = appState.advanceInputPanel(.finishManualStop(
      start.id, input: body.text, context: context))
    else { return }
    let result = await startExecution(job.script, input: job.input, context: job.context).result
    let output = try? result.get().output
    guard appState.advanceInputPanel(.finishManual(job.id, output: output)) != nil else { return }
    runningTask = nil
    textView?.isEditable = true
    switch result {
    case .success(let success):
      appState.setInputText(success.output)
      textView?.replaceText(success.output)
      appState.offerScriptUndo(restoring: job.input, from: job.editor)
      clearPromptText()
      voiceCoordinator.resumeAfterScript()
    case .failure(let error):
      appState.setInputText(job.input)
      textView?.replaceText(job.input, selecting: body.selection)
      appState.reportOperationFailure(scriptErrorMessage(for: error, script: job.script))
      voiceCoordinator.resumeAfterScript(insertingAt: body.voiceInsertionPoint)
    }
  }

  @discardableResult
  func cancelPrompt() -> Bool {
    guard appState.advanceInputPanel(.closePrompt) != nil else { return false }
    clearPromptText()
    return true
  }

  func clearPromptText() {
    appState.promptText = ""
    appState.volatilePromptText = ""
  }

  func undoLastScript() {
    guard appState.advanceInputPanel(.edit) != nil, appState.promptScript == nil,
      let originalText = appState.consumeScriptUndo()
    else { return }
    textView?.clearReplacementPreviews()
    textView?.replaceText(originalText)
    voiceCoordinator.moveVoiceInsertionPoint(toEndOf: originalText)
    voiceCoordinator.recoverVoiceAfterEdit()
  }

  func cycleAutoRunScript() {
    let eligible = appState.settings.script.eligibleAutoRunScripts
    guard !eligible.isEmpty else {
      appState.selectAutoRunScript(nil)
      return
    }
    if let currentId = appState.settings.script.autoRunScriptId,
      let idx = eligible.firstIndex(where: { $0.id == currentId })
    {
      let next = idx + 1
      appState.selectAutoRunScript(next < eligible.count ? eligible[next].id : nil)
    } else {
      appState.selectAutoRunScript(eligible[0].id)
    }
  }

  func runAutoScript(_ script: Script, on text: String) async throws -> String {
    let task = startExecution(script, input: text, context: ScriptRunnerContext(prompt: ""))
    return try await task.value.output
  }

  func cancelExecution() {
    runningTask?.cancel()
    runningTask = nil
  }

  func releaseExecution() {
    runningTask = nil
  }

  private func startExecution(
    _ script: Script, input: String, context: ScriptRunnerContext
  ) -> Task<ScriptRunnerResult, any Error> {
    let runner = makeScriptRunner()
    let task = Task {
      guard let command = script.shellCommand else {
        try Task.checkCancellation()
        throw ScriptRunnerError.emptyScript
      }
      return try await runner.run(command: command, input: input, context: context)
    }
    runningTask = task
    return task
  }

  private func executeBuiltin(_ script: Script) {
    guard let builtin = script.builtin else { return }

    voiceCoordinator.finalizeVolatileForTextOperation()
    let textIncludingFinalizedVoice = textView?.string ?? appState.inputText
    guard case .editing(let editor) = appState.inputPanel else { return }
    let currentSelection = textView?.selectedRange() ?? NSRange(location: 0, length: 0)
    let result = BuiltinTextOperation.apply(
      to: textIncludingFinalizedVoice,
      selection: currentSelection,
      builtin: builtin
    )

    textView?.replaceText(result.text, selecting: result.selection)
    appState.setInputText(result.text)
    voiceCoordinator.moveVoiceInsertionPoint(
      to: result.selection.location + result.selection.length,
      in: result.text
    )
    appState.offerScriptUndo(restoring: textIncludingFinalizedVoice, from: editor)
    voiceCoordinator.recoverVoiceAfterEdit()
  }

  private func collectBody(afterStoppingFrom previousBody: String)
    -> (text: String, selection: NSRange, voiceInsertionPoint: Int)
  {
    let text = appState.inputText
    let selection = textView?.selectedRange() ?? NSRange(location: 0, length: 0)
    let voiceInsertionPoint = voiceCoordinator.voiceInsertionPoint
    let settings = appState.settings.replacement
    guard settings.isAutoReplacementEnabled, !previousBody.utf16.elementsEqual(text.utf16) else {
      return (text, selection, voiceInsertionPoint)
    }
    let application = applyReplacementRules(
      settings.replacementRules, to: text,
      insertionPoints: [selection.location, NSMaxRange(selection), voiceInsertionPoint])
    guard !application.text.utf16.elementsEqual(text.utf16) else {
      return (text, selection, voiceInsertionPoint)
    }
    let start = application.insertionPoints[0]
    let end = application.insertionPoints[1]
    return (application.text, NSRange(location: start, length: end - start), application.insertionPoints[2])
  }

  private func makeScriptContext(body: String, selection: NSRange, prompt: String) -> ScriptRunnerContext {
    let text = body as NSString
    let selectedText = selection.length > 0 && NSMaxRange(selection) <= text.length
      ? text.substring(with: selection) : ""
    return ScriptRunnerContext(
      selection: selectedText,
      selectionStart: String(selection.location),
      selectionEnd: String(NSMaxRange(selection)),
      prompt: prompt
    )
  }

  func scriptErrorMessage(for error: any Error, script: Script) -> String {
    switch error {
    case ScriptRunnerError.emptyScript:
      String(localized: "Script command is empty.")
    case ScriptRunnerError.timeout:
      String(localized: "Script '\(ScriptPresentation.identification(for: script))' timed out.")
    case ScriptRunnerError.nonZeroExit(let code, let stderr):
      String(
        localized:
          "Script '\(ScriptPresentation.identification(for: script))' failed (exit \(code))\(stderr.isEmpty ? "" : ": \(stderr)")")
    case ScriptRunnerError.emptyOutput:
      String(localized: "Script '\(ScriptPresentation.identification(for: script))' produced empty output.")
    default:
      String(describing: error)
    }
  }
}
