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
  private let now: () -> ContinuousClock.Instant
  private static let gapBetweenSpokenTexts = Duration.milliseconds(500)
  private static let longestPauseBeforeDotsShow = Duration.milliseconds(500)
  private static let longestPauseWhileDotsShow = Duration.seconds(VoiceInputTextView.secondsHearingDotsOutlastVoice)
  private var lastSpokenTextAt: ContinuousClock.Instant?
  private var voiceWaitingForText: (since: ContinuousClock.Instant, lastHeardAt: ContinuousClock.Instant)?

  var textView: (any TextViewOperating)?

  private(set) var engine: any VoiceInputEngine
  private(set) var voiceInsertionPoint: Int = 0
  var currentVoiceTarget: InputPanelState.SpeechTarget = .textEditor {
    didSet {
      if currentVoiceTarget != oldValue { stopWaitingForText() }
    }
  }
  private var promptHearingDotsExpiry: Task<Void, Never>?

  private(set) var recognition = VoiceSessionState()
  private var engineSessionID = UUID()
  private var stopTask: Task<Void, Never>?
  private var pendingSpeechDestination: SpeechDestination?
  private var stoppedPromptSpeech: String?
  private var sessionID: UUID {
    (engine as? any TranscriberRestartable)?.recognitionSessionID ?? engineSessionID
  }
  var isStoppingEngine: Bool { recognition.stop != nil }
  private(set) var restartTranscriberTask: Task<Void, Never>?

  var onReplacementInput: (() -> Void)?
  var onCursorAutoReplacement: (() -> Void)?
  var onCaptureWillStart: (() async -> Void)?
  var onCaptureStarted: (() -> Void)?
  var onCaptureWillStop: (() -> Void)?

  func didClosePrompt() {
    if pendingSpeechDestination == .field(.prompt) { pendingSpeechDestination = .closedPrompt }
    currentVoiceTarget = .textEditor
    guard !isStoppingEngine,
      let restartableEngine = engine as? any TranscriberRestartable,
      restartableEngine.hasActiveRecognitionSession
    else { return }

    keepBodyPreview()
    captureCurrentSession()
    restartTranscriberIfNeeded()
  }

  func prepareForPanelStop(retainPreview: Bool) {
    appState.voiceInputNotice = nil
    recognition.transition(.abandonRestart)
    restartTranscriberTask?.cancel()
    if retainPreview, let textView, let insertionPoint = textView.retainVolatileTextForConfirmation() {
      voiceInsertionPoint = insertionPoint
      appState.setInputText(textView.finalizedString)
    }
  }

  func finishScriptSpeech() {
    currentVoiceTarget = appState.promptScript == nil ? .textEditor : .prompt
    discardPendingSpeech()
    moveVoiceInsertionPoint(toEndOf: appState.inputText)
  }

  func resumeAfterScript(insertingAt insertionPoint: Int? = nil) {
    resetState()
    regenerateEngine()
    finishScriptSpeech()
    if let insertionPoint { moveVoiceInsertionPoint(to: insertionPoint, in: appState.inputText) }
    startEngine()
  }

  init(
    appState: AppState,
    makeEngine: @escaping () -> any VoiceInputEngine,
    now: @escaping () -> ContinuousClock.Instant = { .now }
  ) {
    self.now = now
    self.appState = appState
    self.makeEngine = makeEngine
    self.engine = makeEngine()
    self.engine.delegate = self
  }

  func startEngine() {
    guard appState.inputPanel.isEditing, appState.settings.voiceInput.isVoiceInputEnabled else { return }
    appState.voiceReadiness = .preparing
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
    appState.voiceReadiness = .off
    stopWaitingForText()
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

    keepShownPreviews()
    if let textView, !textView.hasMarkedText() { appState.setInputText(textView.finalizedString) }
    if appState.settings.voiceInput.isVoiceInputEnabled {
      regenerateEngine()
      voiceInsertionPoint =
        textView?.selectedRange().location ?? (appState.inputText as NSString).length
      startEngine()
      logger.info("Engine switched while panel visible")
    } else {
      logger.info("Engine disabled while panel visible")
    }
  }

  func cancelEngine() {
    appState.voiceInputNotice = nil
    appState.voiceReadiness = .off
    stopWaitingForText()
    engine.delegate = nil
    onCaptureWillStop?()
    engine.cancel()
  }

  func switchEngine() async {
    guard appState.inputPanel.isEditing else { return }
    appState.voiceInputNotice = nil
    await stopForRecognitionChange()
  }

  func disableEngine() async {
    guard appState.inputPanel.isEditing else { return }
    appState.voiceInputNotice = nil
    appState.clearVoiceError()
    await stopForRecognitionChange()
  }

  private func stopForRecognitionChange() async {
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

  func moveVoiceInsertionPoint(to point: Int, in text: String) {
    voiceInsertionPoint = max(0, min(point, (text as NSString).length))
  }

  func moveVoiceInsertionPoint(toEndOf text: String) {
    moveVoiceInsertionPoint(to: (text as NSString).length, in: text)
  }

  func finalizeRemainingVolatile() {
    if textView?.volatileRange != nil {
      textView?.finalizeVolatileText()
    }
  }

  private func keepBodyPreview() {
    guard let textView, let preview = textView.volatileRange else { return }
    textView.finalizeVolatileText()
    let body = textView.finalizedString
    appState.setInputText(body)
    moveVoiceInsertionPoint(to: NSMaxRange(preview), in: body)
  }

  private func keepShownPreviews() {
    keepBodyPreview()
    if !appState.volatilePromptText.isEmpty {
      appState.promptText += appState.volatilePromptText
      appState.volatilePromptText = ""
    }
    discardPendingSpeech()
  }

  func takeStoppedPromptSpeech() -> String? {
    defer { stoppedPromptSpeech = nil }
    return stoppedPromptSpeech
  }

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
    appState.clearVoiceError()
    stopWaitingForText()
    lastSpokenTextAt = nil
    recognition = VoiceSessionState()
    stopTask = nil
    restartTranscriberTask?.cancel()
    restartTranscriberTask = nil
    discardPendingSpeech()
    stoppedPromptSpeech = nil
    currentVoiceTarget = .textEditor
  }

  private func commitCompositionForBodySpeech(in textView: any TextViewOperating) {
    textView.commitMarkedTextIfNeeded()
    let body = textView.finalizedString
    moveVoiceInsertionPoint(to: NSMaxRange(textView.selectedRange()), in: body)
    appState.setInputText(body)
  }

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
    } else if didMove {
      restartTranscriberIfNeeded()
    }
  }

  func handleTextChanged() {
    restartTranscriberIfNeeded()
  }

  func handlePromptEdit(_ text: String) {
    let capturesPreview = !appState.volatilePromptText.isEmpty
    appState.promptText = text
    appState.volatilePromptText = ""
    if capturesPreview {
      captureCurrentSession()
      restartTranscriberIfNeeded()
    }
    recoverVoiceAfterEdit()
  }

  func recoverVoiceAfterEdit() {
    appState.clearEditingError()
    if appState.voiceErrorMessage != nil { restartTranscriberIfNeeded() }
  }

  func recordLocalFinalization() {
    guard appState.inputPanel.isEditing else { return }
    captureCurrentSession()
  }

  private func captureCurrentSession() {
    stopWaitingForText()
    recognition.transition(.protectPreview(sessionID))
    (engine as? any TranscriberRestartable)?.discardAudioBeforeRestart()
    restartTranscriberTask?.cancel()
  }

  func voiceInput(didFinalize text: String) {
    switch appState.advanceInputPanel(.deliverSpeech) {
    case .stopping(let attempt):
      receiveFinalWhileStopping(text, for: attempt.speechTarget, runsScript: attempt.script != nil)
    case .manualStopping(let start):
      receiveFinalWhileStopping(text, for: start.speechTarget, runsScript: true)
    case .editing:
      guard !recognition.isCapturedSession(sessionID) else {
        logger.notice(
          "Discarded final result while waiting for recognizer restart (length: \(text.count, privacy: .public))")
        return
      }
      noteSpokenText(text)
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
        if let textView, textView.hasMarkedText() {
          guard shouldInsert else { return }
          commitCompositionForBodySpeech(in: textView)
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

  private func receiveFinalWhileStopping(
    _ text: String, for target: InputPanelState.SpeechTarget, runsScript: Bool
  ) {
    guard !recognition.isCapturedSession(sessionID) else { return }
    switch consumeSpeechDestination(defaultingTo: target) {
    case .field(.prompt) where runsScript:
      stoppedPromptSpeech = (stoppedPromptSpeech ?? "") + text
    case .field(.textEditor):
      recognition.transition(.receiveFinal(sessionID))
      let speechPosition = textView?.volatileRange?.location ?? voiceInsertionPoint
      if !runsScript { textView?.clearVolatileText() }
      if let textView,
        let insertionPoint = textView.finalizeSpeechForConfirmation(text, at: speechPosition)
      {
        voiceInsertionPoint = insertionPoint
        appState.setInputText(textView.finalizedString)
      }
    case .field(.prompt), .closedPrompt:
      break
    }
  }

  private var isStoppingToRunScript: Bool {
    switch appState.inputPanel {
    case .manualStopping: true
    case .stopping(let attempt): attempt.script != nil
    default: false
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
    noteSpokenText(text)
    let destination = pendingSpeechDestination ?? .field(target)
    if !text.isEmpty { pendingSpeechDestination = destination }

    switch destination {
    case .field(.prompt):
      appState.volatilePromptText = text
    case .field(.textEditor):
      if let textView, textView.hasMarkedText() {
        guard !text.isEmpty else { return }
        commitCompositionForBodySpeech(in: textView)
      }
      if !text.isEmpty { textView?.clearReplacementPreviews() }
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
    if isStoppingToRunScript {
      keepBodyPreview()
      if !appState.volatilePromptText.isEmpty {
        stoppedPromptSpeech = stoppedPromptSpeech ?? appState.volatilePromptText
      }
      discardPendingSpeech()
    } else {
      keepShownPreviews()
    }
  }

  func voiceInputDidActivateRestart(_ session: UUID) {
    guard recognition.transition(.activateRestart(session)) else { return }
    keepShownPreviews()
  }

  func voiceInputWillStartCapture() async {
    await onCaptureWillStart?()
  }

  func voiceInputDidStartCapture() {
    onCaptureStarted?()
  }

  func voiceInputDidReceiveFirstSound() {
    appState.voiceReadiness = .ready
  }

  func voiceInputDidHearVoice() {
    recognition.transition(.hearVoice)
    guard isHearingVoiceWithoutText else { return }
    let heardAt = now()
    var since = heardAt
    if let voice = voiceWaitingForText {
      let dotsAreShown = voice.lastHeardAt - voice.since >= engine.continuedVoiceBeforeTextIsLate
      let longestPause = dotsAreShown ? Self.longestPauseWhileDotsShow : Self.longestPauseBeforeDotsShow
      if heardAt - voice.lastHeardAt <= longestPause { since = voice.since }
    }
    voiceWaitingForText = (since, heardAt)
    guard heardAt - since >= engine.continuedVoiceBeforeTextIsLate else { return }
    switch currentVoiceTarget {
    case .textEditor: textView?.showHearingDots(at: voiceInsertionPoint)
    case .prompt: showPromptHearingDots()
    }
  }

  private func showPromptHearingDots() {
    if !appState.showsPromptHearingDots { appState.showsPromptHearingDots = true }
    promptHearingDotsExpiry?.cancel()
    promptHearingDotsExpiry = Task { [weak self] in
      try? await Task.sleep(for: Self.longestPauseWhileDotsShow)
      guard !Task.isCancelled else { return }
      self?.hidePromptHearingDots()
    }
  }

  private func hidePromptHearingDots() {
    promptHearingDotsExpiry?.cancel()
    promptHearingDotsExpiry = nil
    if appState.showsPromptHearingDots { appState.showsPromptHearingDots = false }
  }

  private func stopWaitingForText() {
    voiceWaitingForText = nil
    textView?.hideHearingDots()
    hidePromptHearingDots()
  }

  private var isHearingVoiceWithoutText: Bool {
    guard appState.inputPanel.isEditing, appState.voiceReadiness == .ready,
      !isStoppingEngine, !recognition.isRestarting, !recognition.isCapturedSession(sessionID)
    else { return false }
    let isFieldWaitingForText = switch currentVoiceTarget {
    case .textEditor: appState.promptScript == nil && textView?.volatileRange == nil
    case .prompt: appState.promptScript != nil && appState.volatilePromptText.isEmpty
    }
    guard isFieldWaitingForText else { return false }
    return lastSpokenTextAt.map { now() - $0 >= Self.gapBetweenSpokenTexts } ?? true
  }

  private func noteSpokenText(_ text: String) {
    guard !text.isEmpty else { return }
    lastSpokenTextAt = now()
    stopWaitingForText()
  }

  func voiceInputWillStopCapture() {
    onCaptureWillStop?()
  }

  func voiceInput(didEncounterError error: VoiceInputEngineError) {
    guard appState.isInputPanelVisible else { return }
    appState.voiceReadiness = .off
    stopWaitingForText()
    recognition.transition(.abandonRestart)
    if appState.inputPanel.isEditing { keepShownPreviews() }
    appState.reportVoiceError(displayMessage(for: error))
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

  private func displayMessage(for error: VoiceInputEngineError) -> String {
    switch error {
    case .microphoneAccessDenied:
      String(
        localized:
          "Microphone access denied. Open System Settings > Privacy & Security > Microphone.")
    case .modelDownloadFailed(let description):
      String(localized: "Failed to download speech model: \(description)")
    case .modelLoadFailed(let description):
      String(localized: "Failed to load speech model: \(description)")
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
    case .recognitionEnded:
      String(localized: "Speech recognition stopped. Edit the text to try again.")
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
    case .loadingModel:
      String(localized: "Preparing speech model…")
    }
  }

  private func regenerateEngine() {
    appState.clearVoiceError()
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
    stopWaitingForText()
    let id = UUID()
    guard recognition.transition(.requestRestart(id)) else { return }
    restartableEngine.discardAudioBeforeRestart()
    let predecessor = restartTranscriberTask
    restartTranscriberTask = Task { @MainActor [weak self] in
      await predecessor?.value
      guard let self, !Task.isCancelled, self.recognition.transition(.startRestart(id)) else {
        return
      }
      let previousReadiness = self.appState.voiceReadiness
      switch previousReadiness {
      case .off: self.appState.voiceReadiness = .preparing
      case .ready: self.appState.voiceReadiness = .restarting
      case .preparing, .restarting: break
      }
      let succeeded = await restartableEngine.restartTranscriber()
      let finished = self.recognition.transition(
        .finishRestart(
          id, session: restartableEngine.recognitionSessionID, succeeded: succeeded))
      guard finished else { return }
      if succeeded {
        self.appState.clearVoiceError()
      } else if self.appState.voiceReadiness != .ready {
        self.appState.voiceReadiness = previousReadiness
      }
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
