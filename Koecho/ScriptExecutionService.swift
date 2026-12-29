import Foundation
import KoechoCore
import KoechoPlatform

@MainActor
final class ScriptExecutionService {
  var textView: (any TextViewOperating)?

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
    if script.kind == .builtin {
      executeBuiltin(script)
      return
    }

    voiceCoordinator.finalizeRemainingVolatile()
    if let textView, !textView.finalizedString.isEmpty {
      appState.setInputText(textView.finalizedString)
    }
    let action = InputPanelState.Action.startManual(
      id: UUID(), script: script, input: appState.inputText,
      context: makeScriptContext(prompt: appState.promptText + appState.volatilePromptText))
    guard case .manualStopping(let waiting) = appState.advanceInputPanel(action) else { return }
    textView?.isEditable = false
    voiceCoordinator.prepareForManualStop()
    appState.errorMessage = nil

    await voiceCoordinator.stopEngine()
    guard case .manual(let job) = appState.advanceInputPanel(.finishManualStop(waiting.id)) else { return }
    let result = await startExecution(job.script, input: job.input, context: job.context).result
    let body = (try? result.get().output) ?? job.input
    guard appState.advanceInputPanel(.finishManual(job.id, body: body)) != nil else { return }
    runningTask = nil
    textView?.isEditable = true
    appState.setInputText(body)
    textView?.replaceText(body)
    switch result {
    case .success:
      appState.offerScriptUndo(restoring: job.input)
    case .failure(let error):
      appState.reportOperationFailure(scriptErrorMessage(for: error, script: job.script))
    }
    clearPromptText()
    voiceCoordinator.resumeAfterScript()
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
    appState.offerScriptUndo(restoring: textIncludingFinalizedVoice)
    voiceCoordinator.recoverVoiceAfterEdit()
  }

  private func makeScriptContext(prompt: String) -> ScriptRunnerContext {
    let range = textView?.selectedRange() ?? NSRange(location: 0, length: 0)
    let selection: String
    if let textView, range.length > 0,
      range.location + range.length <= (textView.string as NSString).length
    {
      selection = (textView.string as NSString).substring(with: range)
    } else {
      selection = ""
    }
    return ScriptRunnerContext(
      selection: selection,
      selectionStart: String(range.location),
      selectionEnd: String(range.location + range.length),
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
