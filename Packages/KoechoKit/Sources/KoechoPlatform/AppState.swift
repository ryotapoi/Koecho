import AppKit
import KoechoCore
import Observation
import os

public enum VoiceReadiness: Sendable {
  case off
  case preparing
  case restarting
  case ready
}

@MainActor @Observable
public final class AppState {
  private enum PanelError {
    case editing(String)
    case operationFailure(String)
    case voice
  }

  private let logger = Logger(subsystem: Logger.koechoSubsystem, category: "AppState")

  public let settings: Settings

  public private(set) var inputText: String = ""
  public var hasMarkedInputText = false
  public private(set) var scriptUndoText: String?
  public private(set) var lastContent: String?
  public private(set) var inputPanel: InputPanelState = .closed
  public var isInputPanelVisible: Bool { inputPanel.visibleRound != nil }
  public var panelActions: InputPanelState.AvailableActions {
    inputPanel.availableActions(
      hasUndoScript: scriptUndoText != nil,
      hasAutoRunScripts: !settings.script.eligibleAutoRunScripts.isEmpty
    )
  }
  public var promptScript: Script? { inputPanel.visibleRound?.prompt }
  private var panelError: PanelError?
  public private(set) var voiceErrorMessage: String?
  public var errorMessage: String? {
    get {
      switch panelError {
      case .editing(let message), .operationFailure(let message): message
      case .voice: voiceErrorMessage
      case nil: nil
      }
    }
    set { panelError = newValue.map(PanelError.editing) }
  }
  public var promptText: String = ""
  public var volatilePromptText: String = ""
  public var pendingReplacementPattern: String?
  public var voiceReadiness = VoiceReadiness.off
  public var voiceEngineStatus: String?
  public var voiceInputNotice: String?

  public init(settings: Settings) {
    self.settings = settings
  }

  public func reportOperationFailure(_ message: String) {
    panelError = .operationFailure(message)
  }

  public func reportVoiceError(_ message: String) {
    voiceErrorMessage = message
    if case .operationFailure = panelError { return }
    panelError = .voice
  }

  public func clearVoiceError() {
    voiceErrorMessage = nil
    if case .voice = panelError { panelError = nil }
  }

  public func clearEditingError() {
    switch panelError {
    case .editing, .operationFailure: panelError = voiceErrorMessage == nil ? nil : .voice
    case .voice, nil: break
    }
  }

  @discardableResult
  public func advanceInputPanel(_ action: InputPanelState.Action) -> InputPanelState? {
    switch inputPanel.transition(action) {
    case .accepted:
      return inputPanel
    case .advanced(let next):
      inputPanel = next
      return next
    case nil:
      return nil
    }
  }

  public func selectAutoRunScript(_ id: UUID?) {
    guard advanceInputPanel(.selectScript) != nil else { return }
    settings.script.autoRunScriptId = id
  }

  @discardableResult
  public func changeRecognition(_ change: InputPanelState.RecognitionChange) -> Bool {
    guard advanceInputPanel(.changeRecognition) != nil else { return false }
    switch change {
    case .enabled(let enabled): settings.voiceInput.isVoiceInputEnabled = enabled
    case .language(let locale): settings.voiceInput.speechAnalyzerLocale = locale
    }
    return true
  }

  public func setInputText(_ text: String) {
    if text != inputText {
      scriptUndoText = nil
    }
    inputText = text
  }

  public func retainLastContent(_ text: String) {
    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
    lastContent = text
  }

  public func offerScriptUndo(restoring text: String) {
    scriptUndoText = text
  }

  public func discardScriptUndo() {
    scriptUndoText = nil
  }

  public func consumeScriptUndo() -> String? {
    guard let text = scriptUndoText else { return nil }
    scriptUndoText = nil
    inputText = text
    return text
  }
}
