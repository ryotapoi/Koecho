import AppKit
import KoechoCore
import KoechoPlatform
import os

@MainActor
final class VoiceInputCoordinator: VoiceInputDelegate {
  private let logger = Logger(subsystem: Logger.koechoSubsystem, category: "VoiceInputCoordinator")
  private let appState: AppState
  private let makeEngine: () -> any VoiceInputEngine

  var textView: (any TextViewOperating)?

  private(set) var engine: any VoiceInputEngine
  private(set) var voiceInsertionPoint: Int = 0
  var currentVoiceTarget: VoiceTarget = .textEditor

  var localFinalizationState: LocalFinalizationState = .idle
  private var transcriberAlreadyRestarted = false
  private(set) var isStoppingEngine = false
  private var lifecycleID = UUID()
  private var inputSuspension: (id: UUID, confirmation: (target: VoiceTarget, speech: ConfirmationSpeech)?)?
  private var recognitionSwitchStop: RecognitionSwitchStop?
  private var pendingSpeechTarget: VoiceTarget?

  @MainActor
  private final class RecognitionSwitchStop {
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
      await withCheckedContinuation { waiters.append($0) }
    }

    func finish() {
      for waiter in waiters { waiter.resume() }
      waiters.removeAll()
    }
  }

  private var isInputSuspended: Bool { inputSuspension != nil }

  enum ConfirmationSpeech {
    case finalAndVolatile
    case finalOnly
  }

  func suspendInput(forConfirmation speech: ConfirmationSpeech? = nil) -> UUID {
    let id = UUID()
    appState.voiceInputNotice = nil
    inputSuspension = (id, speech.map { (currentVoiceTarget, $0) })
    lifecycleID = UUID()
    restartTranscriberTask?.cancel()
    switch speech {
    case .finalAndVolatile:
      break
    case .finalOnly:
      if let textView, let insertionPoint = textView.retainVolatileTextForConfirmation() {
        voiceInsertionPoint = insertionPoint
        appState.setInputText(textView.finalizedString)
      }
    case nil:
      finalizeRemainingVolatile()
    }
    return id
  }

  func finishSuspension(_ id: UUID, resume: Bool) {
    guard inputSuspension?.id == id else { return }
    inputSuspension = nil
    isStoppingEngine = false
    currentVoiceTarget = .textEditor
    discardPendingSpeech()
    clearLocalFinalizationState()
    moveVoiceInsertionPoint(toEndOf: appState.inputText)
    if resume, appState.isInputPanelVisible, appState.settings.voiceInput.isVoiceInputEnabled {
      startEngine()
    }
  }
  private(set) var restartTranscriberTask: Task<Void, Never>?

  var onReplacementInput: (() -> Void)?
  var onCursorAutoReplacement: (() -> Void)?

  enum VoiceTarget {
    case textEditor
    case prompt
  }

  /// Keep volatile updates out of the editor while a local finalization awaits
  /// a transcriber restart. After restarting, recognition results flow unchanged.
  enum LocalFinalizationState {
    case idle
    case awaitingRestart
    case restarted

    mutating func record() {
      if self != .restarted { self = .awaitingRestart }
    }

    mutating func finishRestart() {
      if self != .idle { self = .restarted }
    }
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
    guard !isInputSuspended, appState.settings.voiceInput.isVoiceInputEnabled else { return }
    engine.start()
  }

  func stopEngine() async {
    let waitsForSwitch = !isInputSuspended || inputSuspension?.confirmation != nil
    let switchStop = waitsForSwitch ? recognitionSwitchStop : nil
    if switchStop != nil {
      // Let the first stop deliver its results, but skip the switch's cleanup
      // and engine restart when it returns.
      lifecycleID = UUID()
    }
    let id = lifecycleID
    isStoppingEngine = true
    if let switchStop {
      await switchStop.wait()
    } else {
      await engine.stop()
    }
    guard lifecycleID == id else { return }
    inputSuspension?.confirmation = nil
    isStoppingEngine = false
  }

  private func stopForRecognitionSwitch() async {
    let stop = RecognitionSwitchStop()
    recognitionSwitchStop = stop
    await engine.stop()
    if recognitionSwitchStop === stop {
      recognitionSwitchStop = nil
    }
    stop.finish()
  }

  func cancelEngine() {
    appState.voiceInputNotice = nil
    engine.delegate = nil
    engine.cancel()
  }

  func switchEngine() async {
    guard !isInputSuspended else { return }
    appState.voiceInputNotice = nil
    lifecycleID = UUID()
    let id = lifecycleID
    // Waiting for an earlier stop here would delay re-enabling with a replacement engine.
    if recognitionSwitchStop == nil {
      await stopForRecognitionSwitch()
    }
    guard lifecycleID == id, !isInputSuspended, appState.isInputPanelVisible,
      appState.settings.voiceInput.isVoiceInputEnabled
    else { return }
    finalizeRemainingVolatile()
    if let textView {
      appState.setInputText(textView.finalizedString)
    }
    regenerateEngine()
    voiceInsertionPoint =
      textView?.selectedRange().location ?? (appState.inputText as NSString).length
    clearLocalFinalizationState()
    engine.start()
    logger.info("Engine switched while panel visible")
  }

  func disableEngine() async {
    appState.voiceInputNotice = nil
    lifecycleID = UUID()
    let id = lifecycleID
    if let recognitionSwitchStop {
      await recognitionSwitchStop.wait()
    } else {
      await stopForRecognitionSwitch()
    }
    guard lifecycleID == id, !isInputSuspended, appState.isInputPanelVisible else { return }
    finalizeRemainingVolatile()
    if let textView {
      appState.setInputText(textView.finalizedString)
    }
    discardPendingSpeech()
    clearLocalFinalizationState()
    logger.info("Engine disabled while panel visible")
  }

  func prepareForShow() {
    resetState()
    regenerateEngine()
    resetShowState()
  }

  private func resetShowState() {
    moveVoiceInsertionPoint(toEndOf: appState.inputText)
    currentVoiceTarget = .textEditor
    clearLocalFinalizationState()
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
    lifecycleID = UUID()
    inputSuspension = nil
    recognitionSwitchStop = nil
    isStoppingEngine = false
    restartTranscriberTask?.cancel()
    discardPendingSpeech()
    clearLocalFinalizationState()
  }

  // MARK: - Text editing hooks

  func handleCursorMoved(_ position: Int) {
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
    }
  }

  func handleTextChanged() {
    restartTranscriberIfNeeded()
  }

  /// Record local finalization before the input operation restarts recognition.
  func recordLocalFinalization() {
    localFinalizationState.record()
  }

  // MARK: - VoiceInputDelegate

  func voiceInput(didFinalize text: String) {
    guard appState.isInputPanelVisible else { return }
    if let inputSuspension {
      guard let confirmation = inputSuspension.confirmation else { return }
      let resultTarget = pendingSpeechTarget ?? confirmation.target
      pendingSpeechTarget = nil
      guard resultTarget == .textEditor else { return }
      let speechPosition = textView?.volatileRange?.location ?? voiceInsertionPoint
      if confirmation.speech == .finalAndVolatile {
        textView?.clearVolatileText()
        clearLocalFinalizationState()
      }
      if let textView,
        let insertionPoint = textView.finalizeSpeechForConfirmation(
          text, at: speechPosition,
          reapplyingAutoReplacement: appState.settings.replacement.isAutoReplacementEnabled)
      {
        voiceInsertionPoint = insertionPoint
        appState.setInputText(textView.finalizedString)
      }
      return
    }

    let deletedSwitchPreview = recognitionSwitchStop != nil && textView?.hasDeletedVoicePreview == true
    discardPendingSpeech()

    switch currentVoiceTarget {
    case .prompt:
      transcriberAlreadyRestarted = false
      appState.volatilePromptText = ""
      appState.promptText += text
      return
    case .textEditor:
      break
    }

    textView?.clearVolatileText()

    clearLocalFinalizationState()

    guard !text.isEmpty, !deletedSwitchPreview else {
      if !isStoppingEngine { onReplacementInput?() }
      return
    }

    insertFinalizedText(text, at: voiceInsertionPoint)

    if !isStoppingEngine {
      onReplacementInput?()
    }
  }

  func voiceInput(didUpdateVolatile text: String) {
    guard appState.isInputPanelVisible else { return }
    let target: VoiceTarget
    if let inputSuspension {
      guard let confirmation = inputSuspension.confirmation,
        confirmation.speech == .finalAndVolatile
      else { return }
      target = pendingSpeechTarget ?? confirmation.target
    } else {
      target = currentVoiceTarget
    }

    switch localFinalizationState {
    case .idle:
      break
    case .awaitingRestart:
      return
    case .restarted:
      clearLocalFinalizationState()
    }

    if !text.isEmpty, pendingSpeechTarget == nil {
      pendingSpeechTarget = target
    }

    switch target {
    case .prompt:
      appState.volatilePromptText = text
      return
    case .textEditor:
      transcriberAlreadyRestarted = false
      if !text.isEmpty { textView?.clearReplacementPreviews() }
      textView?.setVolatileText(text, at: voiceInsertionPoint)
      if text.isEmpty { onReplacementInput?() }
      if textView?.volatileRange != nil {
        pendingSpeechTarget = .textEditor
        appState.discardScriptUndo()
      }
    }
  }

  func voiceInputDidAdvancePastPreview() {
    discardPendingSpeech()
  }

  func voiceInput(didEncounterError error: VoiceInputEngineError) {
    appState.errorMessage = displayMessage(for: error)
  }

  func voiceInput(didUpdateStatus status: VoiceInputEngineStatus?) {
    appState.voiceEngineStatus = status.map { displayMessage(for: $0) }
  }

  func voiceInput(didUpdateNotice notice: VoiceInputEngineNotice?) {
    guard appState.isInputPanelVisible, appState.settings.voiceInput.isVoiceInputEnabled,
      !isInputSuspended, !isStoppingEngine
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
    recognitionSwitchStop = nil
    discardPendingSpeech()
    engine.delegate = nil
    engine = makeEngine()
    engine.delegate = self
  }

  private func discardPendingSpeech() {
    pendingSpeechTarget = nil
    textView?.forgetFinalizedVoicePreview()
  }

  private func clearLocalFinalizationState() {
    localFinalizationState = .idle
    transcriberAlreadyRestarted = false
  }

  private func restartTranscriberIfNeeded() {
    guard !isInputSuspended, !transcriberAlreadyRestarted,
      let restartableEngine = engine as? any TranscriberRestartable
    else { return }
    let id = lifecycleID
    // Set synchronously to prevent duplicate Task creation from handleCursorMoved + handleTextChanged
    transcriberAlreadyRestarted = true
    restartTranscriberTask = Task { @MainActor in
      let didRestart = await restartableEngine.restartTranscriber()
      guard self.lifecycleID == id, !Task.isCancelled else { return }
      if didRestart {
        self.localFinalizationState.finishRestart()
      } else {
        // Restart failed (e.g. not listening): reset flag so next attempt can retry.
        // Don't clearLocalFinalizationState() here — a concurrent restart may be in flight.
        // localFinalizationState will be cleared by didFinalize or clearLocalFinalizationState elsewhere.
        self.transcriberAlreadyRestarted = false
      }
    }
  }

  private func insertFinalizedText(_ text: String, at insertionPoint: Int) {
    guard let textView else { return }
    let clampedPoint = min(insertionPoint, (textView.string as NSString).length)
    let insertedText = textView.insertFinalizedText(text, at: clampedPoint)
    let nsText = insertedText as NSString
    voiceInsertionPoint = clampedPoint + nsText.length
    appState.setInputText(textView.finalizedString)
  }
}
