import AppKit
import KoechoCore

public enum InputPanelState {
  public struct Round {
    public let id: UUID
    public fileprivate(set) var prompt: Script?

    fileprivate init(id: UUID) {
      self.id = id
    }
  }

  public enum SpeechTarget {
    case textEditor
    case prompt
  }

  public struct Editor {
    public fileprivate(set) var round: Round
    public fileprivate(set) var preservedConfirmationInput: String?
  }

  public struct ManualStart {
    public let id: UUID
    public let editor: Editor
    public let script: Script
    public let speechTarget: SpeechTarget
  }

  public struct Manual {
    public let id: UUID
    public let editor: Editor
    public let script: Script
    public let input: String
    public let context: ScriptRunnerContext
  }

  public struct Confirmation {
    public let id: UUID
    public let editor: Editor
    public let target: NSRunningApplication
    public let script: Script?
    public let speechTarget: SpeechTarget
  }

  public enum RecognitionChange {
    case enabled(Bool)
    case language(String)
  }

  public struct Auto {
    public let id: UUID
    public let round: Round
    public let target: NSRunningApplication
    public let script: Script
    public let input: String
  }

  public struct Paste {
    public enum Body {
      case plain(String)
      case preserved(String)
      case scripted(input: String, output: String)
    }

    public let id: UUID
    public let roundID: UUID
    public let target: NSRunningApplication
    public let body: Body
    public fileprivate(set) var openRequested = false

    public var output: String {
      switch body {
      case .plain(let text), .preserved(let text), .scripted(_, let text): text
      }
    }
  }

  case closed
  case deferredOpen
  case editing(Editor)
  case manualStopping(ManualStart)
  case manual(Manual)
  case stopping(Confirmation)
  case stopped(Confirmation)
  case auto(Auto)
  case pasting(Paste)

  public enum Action {
    case openWithHotkey(UUID)
    case hotkeyDuringPaste
    case openDeferred(UUID)
    case edit
    case markJapanese
    case deleteSpeech
    case discardPreservedConfirmationInput(ifChangedTo: String?)
    case restoreScriptInput(preserved: String?)
    case selectScript
    case changeRecognition
    case noTarget
    case speak
    case deliverSpeech
    case showPrompt(Script)
    case closePrompt
    case startManual(id: UUID, script: Script, speechTarget: SpeechTarget)
    case finishManualStop(UUID, input: String, context: ScriptRunnerContext)
    case finishManual(UUID, output: String?)
    case confirm(id: UUID, target: NSRunningApplication, script: Script?, speechTarget: SpeechTarget)
    case finishConfirmStop(UUID)
    case collect(UUID, String)
    case finishAuto(UUID, output: String?)
    case finishPaste(UUID, succeeded: Bool)
    case escape
  }

  public enum Transition {
    case accepted
    case advanced(InputPanelState)
  }

  public func transition(_ action: Action) -> Transition? {
    switch (action, self) {
    case (.openWithHotkey(let id), .closed), (.openDeferred(let id), .deferredOpen):
      return .advanced(.editing(Editor(round: Round(id: id))))
    case (.hotkeyDuringPaste, .pasting(var paste)) where !paste.openRequested:
      paste.openRequested = true
      return .advanced(.pasting(paste))
    case (.edit, .editing), (.markJapanese, .editing), (.deleteSpeech, .editing),
      (.noTarget, .editing), (.speak, .editing), (.deliverSpeech, .editing),
      (.deliverSpeech, .manualStopping), (.deliverSpeech, .stopping):
      return .accepted
    case (.changeRecognition, .closed), (.changeRecognition, .deferredOpen), (.changeRecognition, .editing),
      (.selectScript, .closed), (.selectScript, .deferredOpen), (.selectScript, .editing):
      return .accepted
    case (.speak, .stopping(let attempt)) where attempt.script == nil:
      return .accepted
    case (.discardPreservedConfirmationInput(let current), .editing(var editor)):
      guard let restored = editor.preservedConfirmationInput,
        current?.utf8.elementsEqual(restored.utf8) != true else { return .accepted }
      editor.preservedConfirmationInput = nil
      return .advanced(.editing(editor))
    case (.restoreScriptInput(let preserved), .editing(var editor)) where editor.round.prompt == nil:
      editor.preservedConfirmationInput = preserved
      return .advanced(.editing(editor))
    case (.showPrompt(let script), .editing(var editor)) where editor.round.prompt == nil && script.requiresPrompt:
      editor.round.prompt = script
      return .advanced(.editing(editor))
    case (.escape, .editing(var editor)):
      guard editor.round.prompt != nil else { return .advanced(.closed) }
      editor.round.prompt = nil
      return .advanced(.editing(editor))
    case (.closePrompt, .editing(var editor)) where editor.round.prompt != nil:
      editor.round.prompt = nil
      return .advanced(.editing(editor))
    case (.startManual(let id, let script, let speechTarget), .editing(let editor))
      where acceptsManual(script) && script.kind != .builtin:
      return .advanced(.manualStopping(ManualStart(
        id: id, editor: editor, script: script, speechTarget: speechTarget)))
    case (.finishManualStop(let id, let input, let context), .manualStopping(let start)) where start.id == id:
      return .advanced(.manual(Manual(
        id: id, editor: start.editor, script: start.script, input: input, context: context)))
    case (.finishManual(let id, let output), .manual(let job)) where job.id == id:
      var editor = job.editor
      if let output {
        editor.round.prompt = nil
        editor.preservedConfirmationInput = output
      } else if editor.preservedConfirmationInput?.utf8.elementsEqual(job.input.utf8) != true {
        editor.preservedConfirmationInput = nil
      }
      return .advanced(.editing(editor))
    case (.confirm(let id, let target, let script, let speechTarget), .editing(let editor)):
      return .advanced(.stopping(Confirmation(
        id: id, editor: editor, target: target, script: script, speechTarget: speechTarget)))
    case (.finishConfirmStop(let id), .stopping(let attempt)) where attempt.id == id:
      return .advanced(.stopped(attempt))
    case (.collect(let id, let input), .stopped(let attempt)) where attempt.id == id:
      guard !input.isEmpty else { return .advanced(.closed) }
      if let script = attempt.script {
        return .advanced(.auto(Auto(
          id: id, round: attempt.editor.round, target: attempt.target, script: script, input: input)))
      }
      let body: Paste.Body
      if attempt.editor.preservedConfirmationInput?.utf8.elementsEqual(input.utf8) == true {
        body = .preserved(input)
      } else {
        body = .plain(input)
      }
      return .advanced(.pasting(Paste(
        id: id, roundID: attempt.editor.round.id, target: attempt.target, body: body)))
    case (.finishAuto(let id, let output), .auto(let job)) where job.id == id:
      if let output {
        return .advanced(.pasting(Paste(
          id: id, roundID: job.round.id, target: job.target, body: .scripted(input: job.input, output: output))))
      }
      return .advanced(.editing(Editor(round: job.round, preservedConfirmationInput: job.input)))
    case (.finishPaste(let id, let succeeded), .pasting(let paste)) where paste.id == id:
      if succeeded { return .advanced(paste.openRequested ? .deferredOpen : .closed) }
      let restored: String?
      switch paste.body {
      case .plain: restored = nil
      case .preserved(let input), .scripted(let input, _): restored = input
      }
      return .advanced(.editing(Editor(round: Round(id: paste.roundID), preservedConfirmationInput: restored)))
    case (.escape, .manualStopping), (.escape, .manual),
      (.escape, .stopping), (.escape, .stopped), (.escape, .auto):
      return .advanced(.closed)
    default:
      return nil
    }
  }

  public var visibleRound: Round? {
    switch self {
    case .closed, .deferredOpen, .pasting: nil
    case .editing(let editor): editor.round
    case .manualStopping(let start): start.editor.round
    case .manual(let job): job.editor.round
    case .stopping(let attempt), .stopped(let attempt): attempt.editor.round
    case .auto(let job): job.round
    }
  }

  public var isEditing: Bool {
    if case .editing = self { return true }
    return false
  }

  public var confirmationTarget: NSRunningApplication? {
    switch self {
    case .stopping(let attempt), .stopped(let attempt): attempt.target
    case .auto(let job): job.target
    case .pasting(let paste): paste.target
    case .closed, .deferredOpen, .editing, .manualStopping, .manual: nil
    }
  }

  public var isConfirming: Bool { confirmationTarget != nil }

  public var isRunningScript: Bool {
    switch self {
    case .manualStopping, .manual, .auto: true
    case .stopping(let attempt), .stopped(let attempt): attempt.script != nil
    case .closed, .deferredOpen, .editing, .pasting: false
    }
  }

  public var canSelectAutoScript: Bool { transition(.selectScript) != nil }
  public var canChangeRecognition: Bool { transition(.changeRecognition) != nil }

  public struct AvailableActions {
    public struct ScriptAction {
      public let executionDisabled: Bool
    }

    public let recognitionDisabled: Bool
    public let showsUndoScript: Bool
    public let undoScriptDisabled: Bool
    public let confirmationDisabled: Bool
    public var showsConfirmationProgress: Bool { confirming }
    public let pasteTargetPinDisabled: Bool
    public let hasAutoRunScripts: Bool
    public let autoRunSelectionDisabled: Bool
    public var scriptStripDisabled: Bool { confirming }
    public let scriptReorderingEnabled: Bool
    public let promptExecutionDisabled: Bool
    public var promptCancellationDisabled: Bool { scriptRunning }
    public var promptSubmissionDisabled: Bool { confirming }
    fileprivate let scriptRunning: Bool
    fileprivate let confirming: Bool
    fileprivate let selectedScriptID: UUID?

    public func scriptAction(for id: UUID) -> ScriptAction {
      ScriptAction(
        executionDisabled: scriptRunning || (selectedScriptID != nil && selectedScriptID != id)
      )
    }
  }

  public func availableActions(
    hasUndoScript: Bool = false,
    hasAutoRunScripts: Bool = false
  ) -> AvailableActions {
    let selectedScriptID = visibleRound?.prompt?.id
    let scriptRunning = isRunningScript
    let confirming = isConfirming
    let busy = scriptRunning || confirming
    return AvailableActions(
      recognitionDisabled: !canChangeRecognition,
      showsUndoScript: hasUndoScript,
      undoScriptDisabled: scriptRunning || selectedScriptID != nil,
      confirmationDisabled: busy,
      pasteTargetPinDisabled: !isEditing,
      hasAutoRunScripts: hasAutoRunScripts,
      autoRunSelectionDisabled: !hasAutoRunScripts || !canSelectAutoScript,
      scriptReorderingEnabled: !scriptRunning && selectedScriptID == nil,
      promptExecutionDisabled: busy,
      scriptRunning: scriptRunning,
      confirming: confirming,
      selectedScriptID: selectedScriptID
    )
  }

  public func acceptsManual(_ script: Script) -> Bool {
    guard case .editing(let editor) = self else { return false }
    return editor.round.prompt == nil || editor.round.prompt == script
  }
}
