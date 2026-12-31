@preconcurrency import AVFoundation
import KoechoCore
import Speech
import os

@MainActor
public final class SpeechAnalyzerEngine: VoiceInputEngine, TranscriberRestartable {
  private let logger = Logger(subsystem: Logger.koechoSubsystem, category: "SpeechAnalyzerEngine")
  private let onModelPrepared: @MainActor () -> Void
  private let locale: Locale
  private let deviceUID: String?
  private let verificationCache: SpeechModelVerificationCache
  private let audioInputExclusiveAccess: AudioInputExclusiveAccess
  public private(set) var state: VoiceInputState = .idle
  public var hasActiveRecognitionSession: Bool { resultTask != nil }
  public private(set) var recognitionSessionID = UUID()
  public weak var delegate: (any VoiceInputDelegate)?

  private var analyzer: SpeechAnalyzer?
  private var audioEngine: AVAudioEngine?
  private var microphoneCapture: (any SpeechMicrophoneCapturing)?
  private var inputContinuation: AsyncStream<AnalyzerInput>.Continuation?
  private(set) var startTask: Task<Void, Never>?
  private var recognitionOwner = AsyncOperationOwner()
  private var resultOwner = AsyncOperationOwner()
  private let dependencies: Dependencies
  private var resultTask: Task<Void, Never>?
  private var transcriber: DictationTranscriber?
  private var audioInputAcquisitionID: UUID?
  private var analyzerFormat: AVAudioFormat?
  private var isRestarting = false
  private var hasAudioTap = false
  private var hasReportedAudioConversionFailure = false

  struct Dependencies {
    var permissionAction: @MainActor () -> MicrophonePermissionRule.Action = {
      MicrophonePermissionRule.action(for: AVCaptureDevice.authorizationStatus(for: .audio))
    }
    var requestAccess: @MainActor () async -> Bool = { await AVCaptureDevice.requestAccess(for: .audio) }
    var installationRequest:
      @MainActor (DictationTranscriber) async throws -> (() async throws -> Void)? =
        SpeechModelPreparation.installationRequest(for:)
    var audioInput: @MainActor (AVAudioEngine, String?) throws -> AudioInputConfiguration = configureAudioInput
    var bestFormat: @MainActor (DictationTranscriber, AVAudioFormat) async -> AVAudioFormat? = {
      await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [$0], considering: $1)
    }
    var consumeResults: @MainActor (
      DictationTranscriber, @escaping @MainActor @Sendable (RecognitionResult) -> Bool
    ) async throws -> Void = { transcriber, deliver in
      for try await result in transcriber.results {
        guard deliver(.init(
          text: String(result.text.characters), range: result.range, isFinal: result.isFinal
        )) else { break }
      }
    }
    var finalize: @MainActor (SpeechAnalyzer) async throws -> Void = {
      try await $0.finalizeAndFinishThroughEndOfInput()
    }
    var cancelForRestart: @MainActor (SpeechAnalyzer) async -> Void = {
      await $0.cancelAndFinishNow()
    }
  }

  struct AudioInputConfiguration {
    let format: AVAudioFormat
    let notice: VoiceInputEngineNotice?
    var microphoneCapture: (any SpeechMicrophoneCapturing)?
  }

  struct RecognitionResult {
    let text: String
    let range: CMTimeRange
    let isFinal: Bool
  }

  private struct RecognitionSession {
    let transcriber: DictationTranscriber
    let analyzerFormat: AVAudioFormat
    let inputContinuation: AsyncStream<AnalyzerInput>.Continuation
    let analyzer: SpeechAnalyzer
  }

  private enum RecognitionSessionFormat {
    case determine(from: AVAudioFormat)
    case reuse(AVAudioFormat)
  }

  public static var defaultPreset: DictationTranscriber.Preset {
    var preset = DictationTranscriber.Preset.progressiveLongDictation
    preset.transcriptionOptions.insert(.punctuation)
    preset.reportingOptions.insert(.frequentFinalization)
    return preset
  }

  public convenience init(
    locale: Locale = .current,
    deviceUID: String? = nil,
    onModelPrepared: @escaping @MainActor () -> Void = {}
  ) {
    self.init(
      locale: locale,
      deviceUID: deviceUID,
      verificationCache: .shared,
      audioInputExclusiveAccess: .shared,
      onModelPrepared: onModelPrepared
    )
  }

  init(
    locale: Locale,
    deviceUID: String?,
    verificationCache: SpeechModelVerificationCache,
    audioInputExclusiveAccess: AudioInputExclusiveAccess,
    dependencies: Dependencies = Dependencies(),
    onModelPrepared: @escaping @MainActor () -> Void = {}
  ) {
    self.onModelPrepared = onModelPrepared
    self.dependencies = dependencies
    self.locale = locale
    self.deviceUID = deviceUID
    self.verificationCache = verificationCache
    self.audioInputExclusiveAccess = audioInputExclusiveAccess
  }

  public func start() {
    start(activatingRestart: false)
  }

  private func start(activatingRestart: Bool) {
    switch state {
    case .listening, .stopping: return
    case .idle, .error, .restartPreparationFailed: break
    }
    let owner = recognitionOwner.begin()
    isRestarting = activatingRestart
    hasReportedAudioConversionFailure = false
    state = .listening
    delegate?.voiceInput(didUpdateNotice: nil)
    logger.info("Starting SpeechAnalyzer with locale: \(self.locale.identifier, privacy: .public)")

    recognitionOwner.applyIfCurrent(owner) {
      startTask = Task { @MainActor [weak self] in
        guard let self else { return }
        await self.startRecognition(owner: owner)
        self.recognitionOwner.applyIfCurrent(owner) {
          self.startTask = nil
          self.isRestarting = false
        }
      }
    }
  }

  public func stop() async {
    guard state != .idle, state != .stopping else { return }
    guard let owner = recognitionOwner.current else {
      state = .idle
      return
    }
    state = .stopping
    // Preparation has no audio to finalize. Do not wait for non-cooperative OS calls.
    startTask?.cancel()
    if !hasActiveRecognitionSession {
      finish(.idle) { delegate?.voiceInput(didUpdateStatus: nil) }
      return
    }
    logger.debug("Stopping SpeechAnalyzer")

    if let audioEngine { stopCapture(on: audioEngine) }
    inputContinuation?.finish()

    if let analyzer {
      let finalize = dependencies.finalize
      let finalizeTask = Task { try await finalize(analyzer) }
      switch await TaskTimeout.wait(finalizeTask, seconds: 1) {
      case .completed(.success):
        logger.info("finalizeAndFinishThroughEndOfInput succeeded")
      case .completed(.failure(let error)) where error is CancellationError:
        logger.info("finalizeAndFinishThroughEndOfInput cancelled")
      case .completed(.failure(let error)):
        let nsError = error as NSError
        logger.error(
          "finalizeAndFinishThroughEndOfInput failed: domain=\(nsError.domain, privacy: .public) code=\(nsError.code) error=\(String(describing: error))"
        )
      case .timedOut:
        logger.warning("finalizeAndFinishThroughEndOfInput timed out")
        finalizeTask.cancel()
      }
    }

    guard recognitionOwner.owns(owner) else { return }

    if let resultTask {
      if case .timedOut = await TaskTimeout.wait(resultTask, seconds: 1) {
        logger.warning("Result task timed out during stop, cancelling")
        resultTask.cancel()
      }
    }

    recognitionOwner.applyIfCurrent(owner) {
      finish(.idle) { delegate?.voiceInput(didUpdateStatus: nil) }
      logger.info("SpeechAnalyzer stopped")
    }
  }

  public func cancel() {
    logger.debug("Cancelling SpeechAnalyzer")
    startTask?.cancel()
    inputContinuation?.finish()
    resultTask?.cancel()
    if let audioEngine { stopCapture(on: audioEngine) }
    finish(.idle) { delegate?.voiceInput(didUpdateStatus: nil) }
  }

  private static func configureAudioInput(
    _ audioEngine: AVAudioEngine, _ deviceUID: String?
  ) throws -> AudioInputConfiguration {
    if let deviceUID, let capture = try microphoneCaptureUnaffectedByHeadset(deviceUID) {
      return AudioInputConfiguration(
        format: capture.format, notice: nil, microphoneCapture: capture)
    }
    var notice: VoiceInputEngineNotice?
    let logger = Logger(subsystem: Logger.koechoSubsystem, category: "SpeechAnalyzerEngine")
    if let deviceUID {
      let resolvedID = AudioDeviceListing.resolveDeviceID(forUID: deviceUID)
      audioEngine.inputNode.withAudioUnit { audioUnit in
        if let deviceID = AudioDeviceSelection.engineDeviceID(
          requestedUID: deviceUID,
          resolvedID: resolvedID,
          hasAudioUnit: audioUnit != nil
        ), let audioUnit {
          var id = deviceID
          let status = AudioUnitSetProperty(
            audioUnit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global, 0,
            &id, UInt32(MemoryLayout<AudioDeviceID>.size)
          )
          if status != noErr {
            notice = .microphoneFallback
            logger.warning("Failed to set audio device (status: \(status)), using system default")
          }
        } else {
          notice = .microphoneFallback
          logger.warning(
            "Audio device UID '\(deviceUID, privacy: .public)' not found or audioUnit unavailable, using system default"
          )
        }
      }
    }

    let inputNode = audioEngine.inputNode
    let format = try SpeechAudioCaptureFormat.make(hardware: inputNode.inputFormat(forBus: 0))
    return AudioInputConfiguration(format: format, notice: notice)
  }

  private static func microphoneCaptureUnaffectedByHeadset(
    _ deviceUID: String
  ) throws -> SpeechMicrophoneCapture? {
    guard let deviceID = AudioDeviceListing.resolveDeviceID(forUID: deviceUID),
      !AudioDeviceListing.isBluetooth(deviceID),
      let sampleRate = AudioDeviceListing.nominalSampleRate(of: deviceID)
    else { return nil }
    return try SpeechMicrophoneCapture(deviceUID: deviceUID, sampleRate: sampleRate)
  }

  private func canStart(owner: AsyncOperationToken) -> Bool {
    recognitionOwner.owns(owner) && state == .listening && !Task.isCancelled
  }

  private func startRecognition(owner: AsyncOperationToken) async {
    guard canStart(owner: owner) else { return }
    switch dependencies.permissionAction() {
    case .requestAccess:
      delegate?.voiceInput(didUpdateStatus: .requestingMicrophoneAccess)
      guard canStart(owner: owner) else { return }
      let granted = await dependencies.requestAccess()
      guard canStart(owner: owner) else { return }
      delegate?.voiceInput(didUpdateStatus: nil)
      guard canStart(owner: owner) else { return }
      if !granted {
        reportError(.microphoneAccessDenied)
        return
      }
    case .deny:
      reportError(.microphoneAccessDenied)
      return
    case .proceed:
      break
    }

    guard canStart(owner: owner) else { return }

    let preset = Self.defaultPreset
    logger.info(
      "Preset reportingOptions: \(String(describing: preset.reportingOptions), privacy: .public)")
    logger.info(
      "Preset transcriptionOptions: \(String(describing: preset.transcriptionOptions), privacy: .public)"
    )
    let transcriber = makeTranscriber(preset: preset)

    let localeKey = SpeechLocale.normalizationKey(locale)
    do {
      try await SpeechModelPreparation.ensureModelAvailable(
        localeKey: localeKey,
        verificationCache: verificationCache,
        installationRequest: { [dependencies] in
          try await dependencies.installationRequest(transcriber)
        },
        updateStatus: { [weak self] status in
          guard let self, self.canStart(owner: owner) else { return }
          self.delegate?.voiceInput(didUpdateStatus: status)
        }
      )
    } catch {
      guard canStart(owner: owner) else { return }
      reportError(.modelDownloadFailed(description: error.localizedDescription))
      return
    }
    guard canStart(owner: owner) else { return }

    onModelPrepared()
    _ = await startCapture(transcriber: transcriber, owner: owner)
  }

  private func startCapture(transcriber: DictationTranscriber, owner: AsyncOperationToken) async -> Bool {
    guard canStart(owner: owner) else { return false }
    await delegate?.voiceInputWillStartCapture()
    guard canStart(owner: owner) else { return false }
    let audioEngine = self.audioEngine ?? AVAudioEngine()
    recognitionOwner.applyIfCurrent(owner) { self.audioEngine = audioEngine }

    let audioInput: AudioInputConfiguration
    do {
      audioInput = try dependencies.audioInput(audioEngine, deviceUID)
    } catch {
      if canStart(owner: owner) { reportCaptureError(error) }
      return false
    }
    let inputFormat = audioInput.format

    guard canStart(owner: owner) else { return false }
    guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
      reportCaptureError(VoiceInputEngineError.noAudioInputDevice)
      return false
    }

    delegate?.voiceInput(didUpdateNotice: audioInput.notice)

    let session = await makeRecognitionSession(
      transcriber: transcriber,
      format: analyzerFormat.map { .reuse($0) } ?? .determine(from: inputFormat),
      owner: owner
    )
    guard canStart(owner: owner) else {
      if let session {
        session.inputContinuation.finish()
        await session.analyzer.cancelAndFinishNow()
      }
      return false
    }
    guard let session else {
      recognitionOwner.applyIfCurrent(owner) {
        reportCaptureError(VoiceInputEngineError.noCompatibleAudioFormat)
      }
      return false
    }

    return recognitionOwner.applyIfCurrent(owner) {
      startAudioInput(session, audioEngine: audioEngine, audioInput: audioInput, owner: owner)
    } ?? false
  }

  private func startAudioInput(
    _ session: RecognitionSession,
    audioEngine: AVAudioEngine,
    audioInput: AudioInputConfiguration,
    owner: AsyncOperationToken
  ) -> Bool {
    activate(session)

    if audioInputAcquisitionID == nil {
      let acquisitionID = audioInputExclusiveAccess.acquire()
      guard canStart(owner: owner) else {
        audioInputExclusiveAccess.release(acquisitionID)
        return false
      }
      audioInputAcquisitionID = acquisitionID
    }

    do {
      if let microphoneCapture = audioInput.microphoneCapture {
        self.microphoneCapture = microphoneCapture
        if let deliver = try makeAudioDelivery(from: audioInput.format) {
          try microphoneCapture.start(deliver: deliver)
        }
      } else {
        try installAudioTap(format: audioInput.format)
        guard canStart(owner: owner) else { return false }
        try audioEngine.start()
      }
      delegate?.voiceInputDidStartCapture()
      if isRestarting { delegate?.voiceInputDidActivateRestart(recognitionSessionID) }
      logger.info("Audio input started, listening...")
      return true
    } catch {
      reportCaptureError(error)
      return false
    }
  }

  private func startResultTask(transcriber: DictationTranscriber, owner: AsyncOperationToken) {
    let resultToken = resultOwner.begin()
    let consumeResults = dependencies.consumeResults
    resultTask = Task { @MainActor [weak self] in
      var resultProgress = SpeechResultProgress()
      var resultStreamWasCancelled = false
      let failure: VoiceInputEngineError
      do {
        try await consumeResults(transcriber) { [weak self] result in
          guard let self, self.recognitionOwner.owns(owner), !Task.isCancelled,
            self.state == .listening || self.state == .stopping else { return false }
          return self.resultOwner.applyIfCurrent(resultToken) {
            self.logger.debug("Result: isFinal=\(result.isFinal)")
            if resultProgress.advance(to: result.range, isFinal: result.isFinal) {
              self.delegate?.voiceInputDidAdvancePastPreview()
            }
            return self.resultOwner.applyIfCurrent(resultToken) {
              if result.isFinal {
                self.delegate?.voiceInput(didFinalize: result.text)
              } else {
                self.delegate?.voiceInput(didUpdateVolatile: result.text)
              }
              return true
            } ?? false
          } ?? false
        }
        failure = .recognitionEnded
      } catch is CancellationError {
        resultStreamWasCancelled = true
        failure = .recognitionEnded
      } catch {
        failure = .recognitionError(description: error.localizedDescription)
      }
      guard let self, self.recognitionOwner.owns(owner), !Task.isCancelled,
        self.state == .listening
      else { return }
      self.resultOwner.applyIfCurrent(resultToken) {
        if resultStreamWasCancelled {
          self.logger.notice("Speech recognition result stream cancelled while listening")
        }
        self.reportError(failure)
      }
    }
  }

  private func makeRecognitionSession(
    transcriber: DictationTranscriber,
    format: RecognitionSessionFormat,
    owner: AsyncOperationToken
  ) async -> RecognitionSession? {
    let analyzerFormat: AVAudioFormat

    switch format {
    case let .determine(inputFormat):
      guard let bestFormat = await dependencies.bestFormat(transcriber, inputFormat) else {
        return nil
      }
      analyzerFormat = bestFormat
    case let .reuse(existingFormat):
      analyzerFormat = existingFormat
    }

    guard canStart(owner: owner) else { return nil }
    let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
    let analyzer = SpeechAnalyzer(inputSequence: stream, modules: [transcriber])
    return RecognitionSession(
      transcriber: transcriber,
      analyzerFormat: analyzerFormat,
      inputContinuation: continuation,
      analyzer: analyzer
    )
  }

  private func activate(_ session: RecognitionSession) {
    recognitionSessionID = UUID()
    transcriber = session.transcriber
    analyzerFormat = session.analyzerFormat
    inputContinuation = session.inputContinuation
    analyzer = session.analyzer
    if let owner = recognitionOwner.current {
      startResultTask(transcriber: session.transcriber, owner: owner)
    }
  }

  private func makeTranscriber(
    preset: DictationTranscriber.Preset
  ) -> DictationTranscriber {
    DictationTranscriber(locale: locale, preset: preset)
  }

  private func stopCapture(on audioEngine: AVAudioEngine) {
    removeAudioTap(from: audioEngine)
    delegate?.voiceInputWillStopCapture()
    stopAudioInput(audioEngine)
  }

  private func stopAudioInput(_ audioEngine: AVAudioEngine) {
    microphoneCapture?.stop()
    microphoneCapture = nil
    audioEngine.stop()
  }

  private func removeAudioTap(from audioEngine: AVAudioEngine) {
    guard hasAudioTap else { return }
    audioEngine.inputNode.removeTap(onBus: 0)
    hasAudioTap = false
  }

  private func installAudioTap(format inputFormat: AVAudioFormat) throws {
    guard let audioEngine, let deliver = try makeAudioDelivery(from: inputFormat) else { return }
    let inputNode = audioEngine.inputNode
    // A nonnil tap format applies the client format through the engine's node API.
    try inputNode.installAudioTap(
      onBus: 0, bufferSize: 4096, format: inputFormat
    ) { @Sendable buffer, _ in
      deliver(AVAudioPCMBuffer(copying: buffer))
    }
    hasAudioTap = true
    guard inputNode.outputFormat(forBus: 0) == inputFormat else {
      throw VoiceInputEngineError.audioFormatConversionNotSupported
    }
  }

  private func makeAudioDelivery(
    from inputFormat: AVAudioFormat
  ) throws -> (@Sendable (AVAudioPCMBuffer) -> Void)? {
    guard let analyzerFormat, let continuation = inputContinuation else { return nil }
    let converter = try SpeechAudioConverter(input: inputFormat, output: analyzerFormat)
    let reportConversionFailure = makeAudioConversionFailureHandler()
    return { buffer in
      Self.deliverAudioConversion(
        converter.convert(buffer), to: continuation, reportFailure: reportConversionFailure)
    }
  }

  func makeAudioConversionFailureHandler() -> @Sendable () async -> Void {
    let owner = recognitionOwner.current
    return { [weak self] in
      await self?.reportAudioConversionFailure(owner: owner)
    }
  }

  private func reportAudioConversionFailure(owner: AsyncOperationToken?) {
    guard let owner, state == .listening,
      !hasReportedAudioConversionFailure else { return }
    recognitionOwner.applyIfCurrent(owner) {
      hasReportedAudioConversionFailure = true
      delegate?.voiceInput(didUpdateNotice: .audioConversionFailure)
    }
  }

  nonisolated static func deliverAudioConversion(
    _ result: SpeechAudioConverter.Result,
    to continuation: AsyncStream<AnalyzerInput>.Continuation,
    reportFailure: @escaping @Sendable () async -> Void
  ) {
    switch result {
    case .audio(let buffer):
      continuation.yield(AnalyzerInput(buffer: buffer))
    case .noOutput:
      break
    case .failure:
      Task { await reportFailure() }
    }
  }

  @discardableResult
  public func restartTranscriber() async -> Bool {
    guard !Task.isCancelled, !isRestarting, startTask == nil else { return false }
    enum RestartPath {
      case startFromError
      case rebuildTranscriber(AsyncOperationToken)
    }

    let path: RestartPath
    switch state {
    case .listening:
      guard let owner = recognitionOwner.current else { return false }
      path = .rebuildTranscriber(owner)
    case .restartPreparationFailed:
      path = .rebuildTranscriber(recognitionOwner.begin())
      state = .listening
    case .error(.modelDownloadFailed):
      return false
    case .error:
      path = .startFromError
    case .idle, .stopping:
      return false
    }

    let startedAt = ContinuousClock.now
    var outcome = "interrupted"
    defer {
      let elapsedMilliseconds = Int((ContinuousClock.now - startedAt) / .milliseconds(1))
      logger.notice(
        "Transcriber restart finished: \(outcome, privacy: .public) after \(elapsedMilliseconds, privacy: .public) ms"
      )
    }
    logger.notice("Transcriber restart started")

    switch path {
    case .startFromError:
      start(activatingRestart: true)
      guard let retryOwner = recognitionOwner.current else { return false }
      await startTask?.value
      if canStart(owner: retryOwner) && hasActiveRecognitionSession {
        outcome = "restarted"
        return true
      }
      if !Task.isCancelled {
        switch state {
        case .restartPreparationFailed:
          outcome = "capture failed"
        case .error:
          outcome = "startup failed"
        case .idle, .listening, .stopping:
          break
        }
      }
      return false
    case .rebuildTranscriber(let owner):
      isRestarting = true
      defer { recognitionOwner.applyIfCurrent(owner) { isRestarting = false } }

      if let audioEngine {
        removeAudioTap(from: audioEngine)
        stopAudioInput(audioEngine)
        inputContinuation?.finish()
        let cleanupTimeout = 1.0
        let oldResultTask = resultTask
        resultOwner.invalidate()
        if let retiringAnalyzer = analyzer {
          analyzer = nil
          let cancelForRestart = dependencies.cancelForRestart
          let cancellation = Task { await cancelForRestart(retiringAnalyzer) }
          if case .timedOut = await TaskTimeout.wait(cancellation, seconds: cleanupTimeout) {
            cancellation.cancel()
            guard recognitionOwner.owns(owner), state == .listening else { return false }
            outcome = "analyzer cancellation timed out"
            reportError(.recognitionRestartTimedOut, canRetryPreparation: true)
            return false
          }
        }
        oldResultTask?.cancel()
        let remaining = cleanupTimeout - (ContinuousClock.now - startedAt) / .seconds(1)
        if let oldResultTask,
          case .timedOut = await TaskTimeout.wait(oldResultTask, seconds: max(0, remaining))
        {
          logger.warning("Result task timed out during restart, cancelling")
          oldResultTask.cancel()
        }
      }

      guard canStart(owner: owner) else { return false }
      guard
        await startCapture(
          transcriber: makeTranscriber(preset: Self.defaultPreset),
          owner: owner
        )
      else {
        if case .restartPreparationFailed = state { outcome = "capture failed" }
        return false
      }
      guard canStart(owner: owner) else { return false }
      outcome = "restarted"
      return true
    }
  }

  private func reportCaptureError(_ error: Error) {
    reportError(
      (error as? VoiceInputEngineError)
        ?? .audioEngineStartFailed(description: error.localizedDescription),
      canRetryPreparation: isRestarting)
  }

  private func reportError(_ error: VoiceInputEngineError, canRetryPreparation: Bool = false) {
    let description = String(describing: error)
    logger.error("\(description, privacy: .public)")
    let owner = recognitionOwner.current
    finish(canRetryPreparation ? .restartPreparationFailed(error) : .error(error)) {
      delegate?.voiceInput(didUpdateNotice: nil)
      if let owner {
        recognitionOwner.applyIfCurrent(owner) { delegate?.voiceInput(didEncounterError: error) }
      }
    }
  }

  private func finish(_ finalState: VoiceInputState, notify: () -> Void) {
    let owner = recognitionOwner.current
    resultOwner.invalidate()
    startTask?.cancel()
    startTask = nil
    resultTask?.cancel()
    inputContinuation?.finish()
    if let analyzer {
      Task { await analyzer.cancelAndFinishNow() }
    }
    isRestarting = false
    if let audioEngine { stopCapture(on: audioEngine) }
    audioEngine = nil
    analyzer = nil
    transcriber = nil
    inputContinuation = nil
    resultTask = nil
    analyzerFormat = nil
    let acquisitionID = audioInputAcquisitionID
    audioInputAcquisitionID = nil
    state = finalState
    if let acquisitionID { audioInputExclusiveAccess.release(acquisitionID) }
    if let owner {
      recognitionOwner.applyIfCurrent(owner, notify)
      recognitionOwner.applyIfCurrent(owner) { recognitionOwner.invalidate() }
    } else {
      notify()
    }
  }
}

struct SpeechResultProgress {
  private var pendingRange: CMTimeRange?

  mutating func advance(to range: CMTimeRange, isFinal: Bool) -> Bool {
    let startsAfterPending = pendingRange.map { CMTimeCompare($0.end, range.start) <= 0 } ?? false
    pendingRange = isFinal ? nil : range
    return startsAfterPending
  }
}
