import AppKit
import KoechoCore
import KoechoPlatform
import os

@MainActor
final class VoiceInputCoordinator: VoiceInputDelegate {
  private enum SpeechDestination: Equatable {
    case field(InputPanelState.SpeechTarget)
    case closedPrompt
  }

  private let logger = Logger(subsystem: Logger.koechoSubsystem, category: "VoiceInputCoordinator")
  private let appState: AppState
  private let makeEngine: () -> any VoiceInputEngine

  var textView: (any TextViewOperating)?

  private(set) var engine: any VoiceInputEngine
  private(set) var voiceInsertionPoint: Int = 0
  var currentVoiceTarget: InputPanelState.SpeechTarget = .textEditor

  private(set) var recognition = VoiceSessionState()
  private var engineSessionID = UUID()
  private var stopTask: Task<Void, Never>?
  private var pendingSpeechDestination: SpeechDestination?
  private var speechDeferredByComposition: [String] = []
  private var sessionID: UUID {
    (engine as? any TranscriberRestartable)?.recognitionSessionID ?? engineSessionID
  }
  var isStoppingEngine: Bool { recognition.stop != nil }
  private(set) var restartTranscriberTask: Task<Void, Never>?

  var onReplacementInput: (() -> Void)?
  var onCursorAutoReplacement: (() -> Void)?

  func didClosePrompt() {
    if pendingSpeechDestination == .field(.prompt) { pendingSpeechDestination = .closedPrompt }
    currentVoiceTarget = .textEditor
    guard !isStoppingEngine,
      let restartableEngine = engine as? any TranscriberRestartable,
      restartableEngine.hasActiveRecognitionSession
    else { return }

    if let textView, let preview = textView.volatileRange {
      textView.finalizeVolatileText()
      let body = textView.finalizedString
      appState.setInputText(body)
      moveVoiceInsertionPoint(to: NSMaxRange(preview), in: body)
    }
    captureCurrentSession()
    restartTranscriberIfNeeded()
  }

  func prepareForConfirmation(retainPreview: Bool) {
    prepareForManualStop()
    if retainPreview, let textView, let insertionPoint = textView.retainVolatileTextForConfirmation() {
      voiceInsertionPoint = insertionPoint
      appState.setInputText(textView.finalizedString)
    }
  }

  func prepareForManualStop() {
    appState.voiceInputNotice = nil
    recognition.transition(.abandonRestart)
    restartTranscriberTask?.cancel()
  }

  func finishConfirmation() {
    currentVoiceTarget = .textEditor
    discardPendingSpeech()
    moveVoiceInsertionPoint(toEndOf: appState.inputText)
  }

  func resumeAfterManualScript() {
    finishConfirmation()
    regenerateEngine()
    startEngine()
  }

  init(
    appState: AppState,
    makeEngine: @escaping () -> any VoiceInputEngine
  ) {
    self.appState = appState
    self.makeEngine = makeEngine
    self.engine = makeEngine()
    self.engine.delegate = self
  }

  // MARK: - Engine lifecycle

  func startEngine() {
    guard appState.inputPanel.isEditing, appState.settings.voiceInput.isVoiceInputEnabled else { return }
    engine.start()
  }

  func stopEngine() async {
    if let stopTask {
      await stopTask.value
    } else {
      await beginStop(.panel(UUID())).value
    }
  }

  private func beginStop(_ stop: VoiceSessionState.Stop) -> Task<Void, Never> {
    recognition.transition(.stop(stop))
    restartTranscriberTask?.cancel()
    let stoppingEngine = engine
    let task = Task.immediate { @MainActor [weak self] in
      await stoppingEngine.stop()
      self?.finishStop(stop)
    }
    if recognition.stop?.id == stop.id { stopTask = task }
    return task
  }

  private func finishStop(_ stop: VoiceSessionState.Stop) {
    guard recognition.transition(.finishStop(stop.id)) else { return }
    stopTask = nil
    guard case .recognition = stop else { return }
    engine.delegate = nil
    guard appState.inputPanel.isEditing else { return }

    finalizeRemainingVolatile()
    if let textView, !textView.hasMarkedText() { appState.setInputText(textView.finalizedString) }
    if appState.settings.voiceInput.isVoiceInputEnabled {
      regenerateEngine()
      voiceInsertionPoint =
        textView?.selectedRange().location ?? (appState.inputText as NSString).length
      startEngine()
      logger.info("Engine switched while panel visible")
    } else {
      discardPendingSpeech()
      logger.info("Engine disabled while panel visible")
    }
  }

  func cancelEngine() {
    appState.voiceInputNotice = nil
    engine.delegate = nil
    engine.cancel()
  }

  func switchEngine() async {
    guard appState.inputPanel.isEditing else { return }
    appState.voiceInputNotice = nil
    if let stop = recognition.stop, case .recognition = stop {
      // Re-enabling with a new engine does not require the old session to finish.
      finishStop(stop)
    } else {
      await beginStop(.recognition(UUID())).value
    }
  }

  func disableEngine() async {
    guard appState.inputPanel.isEditing else { return }
    appState.voiceInputNotice = nil
    clearRestartError(from: engine.state)
    if let stopTask {
      await stopTask.value
    } else {
      await beginStop(.recognition(UUID())).value
    }
  }

  func prepareForShow() {
    resetState()
    regenerateEngine()
    moveVoiceInsertionPoint(toEndOf: appState.inputText)
  }

  // MARK: - Voice insertion point

  /// Move the voice insertion point, keeping it within the bounds of `text`.
  func moveVoiceInsertionPoint(to point: Int, in text: String) {
    voiceInsertionPoint = max(0, min(point, (text as NSString).length))
  }

  /// Move the voice insertion point to the end of `text`.
  func moveVoiceInsertionPoint(toEndOf text: String) {
    moveVoiceInsertionPoint(to: (text as NSString).length, in: text)
  }

  func finalizeRemainingVolatile() {
    if textView?.volatileRange != nil {
      textView?.finalizeVolatileText()
    }
  }

  /// Finalize volatile editor text before a whole-document operation.
  /// Wait for the transcriber restart before displaying more volatile text.
  func finalizeVolatileForTextOperation() {
    guard let textView, let range = textView.volatileRange else {
      textView?.finalizeVolatileText()
      return
    }
    guard range.location + range.length <= (textView.string as NSString).length else {
      textView.clearVolatileText()
      return
    }

    textView.finalizeVolatileText()
    recordLocalFinalization()
    restartTranscriberIfNeeded()
  }

  func resetState() {
    appState.voiceInputNotice = nil
    recognition = VoiceSessionState()
    stopTask = nil
    restartTranscriberTask?.cancel()
    restartTranscriberTask = nil
    discardPendingSpeech()
    speechDeferredByComposition.removeAll()
    currentVoiceTarget = .textEditor
  }

  func finishDeferredSpeechBeforeClosing() {
    if !speechDeferredByComposition.isEmpty { textView?.commitMarkedTextIfNeeded() }
  }

  func insertSpeechAfterComposition() {
    guard let textView, !speechDeferredByComposition.isEmpty else { return }
    let results = speechDeferredByComposition
    speechDeferredByComposition.removeAll()
    voiceInsertionPoint = NSMaxRange(textView.selectedRange())
    for text in results {
      insertFinalizedText(text, at: voiceInsertionPoint)
    }
    if appState.isInputPanelVisible { appState.setInputText(textView.finalizedString) }
  }

  // MARK: - Text editing hooks

  func handleCursorMoved(_ position: Int, didMove: Bool = true) {
    voiceInsertionPoint = position
    if let textView, textView.volatileRange != nil {
      if let range = textView.volatileRange,
        range.location + range.length <= (textView.string as NSString).length
      {
        textView.finalizeVolatileText()
        recordLocalFinalization()
      } else {
        textView.clearVolatileText()
      }
      appState.setInputText(textView.finalizedString)
      onCursorAutoReplacement?()
      restartTranscriberIfNeeded()
    } else if didMove, case .restartPreparationFailed = engine.state {
      restartTranscriberIfNeeded()
    }
  }

  func handleTextChanged() {
    restartTranscriberIfNeeded()
  }

  /// Record local finalization before the input operation restarts recognition.
  func recordLocalFinalization() {
    guard appState.inputPanel.isEditing else { return }
    captureCurrentSession()
  }

  private func captureCurrentSession() {
    recognition.transition(.protectPreview(sessionID))
    restartTranscriberTask?.cancel()
  }

  // MARK: - VoiceInputDelegate

  func voiceInput(didFinalize text: String) {
    switch appState.advanceInputPanel(.deliverSpeech) {
    case .stopping(let attempt):
      guard !recognition.isCapturedSession(sessionID) else { return }
      guard consumeSpeechDestination(defaultingTo: attempt.speechTarget) == .field(.textEditor) else { return }
      recognition.transition(.receiveFinal(sessionID))
      let speechPosition = textView?.volatileRange?.location ?? voiceInsertionPoint
      if attempt.script == nil { textView?.clearVolatileText() }
      if let textView,
        let insertionPoint = textView.finalizeSpeechForConfirmation(text, at: speechPosition)
      {
        voiceInsertionPoint = insertionPoint
        appState.setInputText(textView.finalizedString)
      }
    case .editing:
      guard !recognition.isCapturedSession(sessionID) else {
        logger.notice(
          "Discarded final result while waiting for recognizer restart (length: \(text.count, privacy: .public))")
        return
      }
      guard case .field(let target) = consumeSpeechDestination(defaultingTo: currentVoiceTarget) else { return }
      if target == .textEditor { recognition.transition(.receiveFinal(sessionID)) }
      let deletedSwitchPreview = recognition.stop != nil && textView?.hasDeletedVoicePreview == true
      textView?.forgetFinalizedVoicePreview()

      switch target {
      case .prompt:
        appState.volatilePromptText = ""
        appState.promptText += text
      case .textEditor:
        let shouldInsert = !text.isEmpty && !deletedSwitchPreview
        if textView?.hasMarkedText() == true {
          if shouldInsert { speechDeferredByComposition.append(text) }
          return
        }
        let speechPosition = textView?.volatileRange?.location ?? voiceInsertionPoint
        textView?.clearVolatileText()
        if let textView, shouldInsert {
          insertFinalizedText(text, at: speechPosition)
          appState.setInputText(textView.finalizedString)
        }
        if !recognition.suppressesReplacement { onReplacementInput?() }
      }
    default:
      break
    }
  }

  func voiceInput(didUpdateVolatile text: String) {
    let target: InputPanelState.SpeechTarget
    switch appState.advanceInputPanel(.speak) {
    case .editing:
      target = currentVoiceTarget
    case .stopping(let attempt):
      target = attempt.speechTarget
    default:
      return
    }

    guard recognition.transition(.receivePreview) else {
      logger.notice(
        "Discarded preview result while waiting for recognizer restart (length: \(text.count, privacy: .public))")
      return
    }
    let destination = pendingSpeechDestination ?? .field(target)
    if !text.isEmpty { pendingSpeechDestination = destination }

    switch destination {
    case .field(.prompt):
      appState.volatilePromptText = text
    case .field(.textEditor):
      if !text.isEmpty { textView?.clearReplacementPreviews() }
      guard textView?.hasMarkedText() != true else { return }
      textView?.setVolatileText(text, at: voiceInsertionPoint)
      if text.isEmpty { onReplacementInput?() }
      if textView?.volatileRange != nil {
        appState.discardScriptUndo()
      }
    case .closedPrompt:
      break
    }
  }

  func voiceInputDidAdvancePastPreview() {
    guard !recognition.isCapturedSession(sessionID) else { return }
    discardPendingSpeech()
  }

  func voiceInputDidActivateRestart(_ session: UUID) {
    guard recognition.transition(.activateRestart(session)) else { return }
    discardPendingSpeech()
  }

  func voiceInput(didEncounterError error: VoiceInputEngineError) {
    guard appState.isInputPanelVisible else { return }
    appState.errorMessage = displayMessage(for: error)
  }

  func voiceInput(didUpdateStatus status: VoiceInputEngineStatus?) {
    guard appState.isInputPanelVisible else { return }
    appState.voiceEngineStatus = status.map { displayMessage(for: $0) }
  }

  func voiceInput(didUpdateNotice notice: VoiceInputEngineNotice?) {
    guard appState.inputPanel.isEditing, appState.settings.voiceInput.isVoiceInputEnabled,
      !isStoppingEngine
    else { return }
    appState.voiceInputNotice = notice.map { notice in
      switch notice {
      case .microphoneFallback:
        String(localized: "Selected microphone unavailable. Using the system default microphone.")
      case .audioConversionFailure:
        String(localized: "Audio conversion failed. Voice input will continue.")
      }
    }
  }

  // MARK: - Display message conversion

  private func displayMessage(for error: VoiceInputEngineError) -> String {
    switch error {
    case .microphoneAccessDenied:
      String(
        localized:
          "Microphone access denied. Open System Settings > Privacy & Security > Microphone.")
    case .modelDownloadFailed(let description):
      String(localized: "Failed to download speech model: \(description)")
    case .noAudioInputDevice:
      String(localized: "No audio input device available.")
    case .noCompatibleAudioFormat:
      String(localized: "No compatible audio format available.")
    case .audioFormatConversionNotSupported:
      String(localized: "Audio format conversion not supported.")
    case .audioEngineStartFailed(let description):
      String(localized: "Failed to start audio engine: \(description)")
    case .recognitionRestartTimedOut:
      String(localized: "Speech recognition took too long to restart.")
    case .recognitionError(let description):
      String(localized: "Speech recognition error: \(description)")
    }
  }

  private func displayMessage(for status: VoiceInputEngineStatus) -> String {
    switch status {
    case .requestingMicrophoneAccess:
      String(localized: "Requesting microphone access...")
    case .downloadingModel:
      String(localized: "Downloading speech model...")
    }
  }

  // MARK: - Private helpers

  private func regenerateEngine() {
    recognition = VoiceSessionState()
    discardPendingSpeech()
    engine.delegate = nil
    engineSessionID = UUID()
    engine = makeEngine()
    engine.delegate = self
  }

  private func consumeSpeechDestination(defaultingTo target: InputPanelState.SpeechTarget)
    -> SpeechDestination
  {
    defer { pendingSpeechDestination = nil }
    return pendingSpeechDestination ?? .field(target)
  }

  private func discardPendingSpeech() {
    pendingSpeechDestination = nil
    textView?.forgetFinalizedVoicePreview()
  }

  private func restartTranscriberIfNeeded() {
    guard appState.inputPanel.isEditing, appState.settings.voiceInput.isVoiceInputEnabled,
      let restartableEngine = engine as? any TranscriberRestartable
    else { return }
    let engine = engine
    let id = UUID()
    guard recognition.transition(.requestRestart(id)) else { return }
    let predecessor = restartTranscriberTask
    restartTranscriberTask = Task { @MainActor [weak self] in
      await predecessor?.value
      guard let self, !Task.isCancelled, self.recognition.transition(.startRestart(id)) else {
        return
      }
      self.clearRestartError(from: engine.state)
      let succeeded = await restartableEngine.restartTranscriber()
      self.recognition.transition(
        .finishRestart(
          id, session: restartableEngine.recognitionSessionID, succeeded: succeeded))
    }
  }

  private func clearRestartError(from state: VoiceInputState) {
    if case .restartPreparationFailed(let error) = state,
      appState.errorMessage == displayMessage(for: error)
    {
      appState.errorMessage = nil
    }
  }

  private func insertFinalizedText(_ text: String, at insertionPoint: Int) {
    guard let textView else { return }
    let clampedPoint = min(insertionPoint, (textView.string as NSString).length)
    let insertedText = textView.insertFinalizedText(text, at: clampedPoint)
    let nsText = insertedText as NSString
    voiceInsertionPoint = clampedPoint + nsText.length
  }
}
