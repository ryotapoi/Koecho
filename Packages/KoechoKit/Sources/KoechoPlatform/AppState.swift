import AppKit
import KoechoCore
import Observation
import os

@MainActor @Observable
public final class AppState {
  private let logger = Logger(subsystem: Logger.koechoSubsystem, category: "AppState")

  public let settings: Settings

  public private(set) var inputText: String = ""
  public private(set) var scriptUndoText: String?
  public private(set) var lastContent: String?
  public private(set) var inputPanel: InputPanelState = .closed
  public var isInputPanelVisible: Bool { inputPanel.visibleRound != nil }
  public var isRunningScript: Bool { inputPanel.isRunningScript }
  public var promptScript: Script? { inputPanel.visibleRound?.prompt }
  public var errorMessage: String?
  public var promptText: String = ""
  public var volatilePromptText: String = ""
  public var pendingReplacementPattern: String?
  public var voiceEngineStatus: String?
  public var voiceInputNotice: String?

  public init(settings: Settings) {
    self.settings = settings
  }

  public convenience init() {
    self.init(settings: Settings())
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
    // Closing an empty panel must not discard the previous recoverable content.
    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
    lastContent = text
  }

  @discardableResult
  public func copyLastContentToClipboard(using pasteboard: NSPasteboard = .general) -> Bool {
    guard let lastContent else { return false }
    pasteboard.clearContents()
    return pasteboard.setString(lastContent, forType: .string)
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
