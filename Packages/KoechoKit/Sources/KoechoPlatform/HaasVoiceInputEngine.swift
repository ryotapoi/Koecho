import AVFoundation
import KoechoCore
import os

@MainActor
public final class HaasVoiceInputEngine: VoiceInputEngine, TranscriberRestartable {
  private static let secondsToFinishSpeech = 2.0

  private let logger = Logger(subsystem: Logger.koechoSubsystem, category: "HaasVoiceInputEngine")
  private let deviceUID: String?
  private let audioInputExclusiveAccess: AudioInputExclusiveAccess
  private let recognizer: any HaasRecognizing
  private let settings: VoiceInputSettings
  private let dependencies: Dependencies
  public let continuedVoiceBeforeTextIsLate = Duration.zero
  public private(set) var state: VoiceInputState = .idle
  public private(set) var recognitionSessionID = UUID()
  public var hasActiveRecognitionSession: Bool { transcriptionTask != nil }
  public weak var delegate: (any VoiceInputDelegate)?

  private var owner = AsyncOperationOwner()
  private(set) var startTask: Task<Void, Never>?
  private var transcriptionTask: Task<Void, Never>?
  private var microphone: (any SpeechMicrophoneCapturing)?
  private typealias AudioDelivery = @Sendable (AVAudioPCMBuffer) -> Void
  private var resultOwner = AsyncOperationOwner()
  private var samples: AsyncStream<[Float]>.Continuation?
  private var audioInputAcquisitionID: UUID?
  private var hasReportedAudioConversionFailure = false
  private var progress = HaasSpeechProgress()

  struct Dependencies {
    var permissionAction: @MainActor () -> MicrophonePermissionRule.Action = {
      MicrophonePermissionRule.action(for: AVCaptureDevice.authorizationStatus(for: .audio))
    }
    var requestAccess: @MainActor () async -> Bool = { await AVCaptureDevice.requestAccess(for: .audio) }
    var audioInput: @MainActor (String?) throws -> SpeechAnalyzerEngine.AudioInputConfiguration =
      SpeechAnalyzerEngine.configureAudioInput
  }

  public convenience init(deviceUID: String?, installation: HaasModelInstallation, settings: VoiceInputSettings) {
    self.init(
      deviceUID: deviceUID, recognizer: installation.recognizer, settings: settings,
      audioInputExclusiveAccess: .shared, dependencies: Dependencies())
  }

  init(
    deviceUID: String?, recognizer: any HaasRecognizing, settings: VoiceInputSettings,
    audioInputExclusiveAccess: AudioInputExclusiveAccess,
    dependencies: Dependencies
  ) {
    self.deviceUID = deviceUID
    self.recognizer = recognizer
    self.settings = settings
    self.audioInputExclusiveAccess = audioInputExclusiveAccess
    self.dependencies = dependencies
  }

  public func start() {
    start(activatingRestart: false)
  }

  private func start(activatingRestart: Bool) {
    switch state {
    case .listening, .stopping: return
    case .idle, .error, .restartPreparationFailed: break
    }
    let token = owner.begin()
    state = .listening
    delegate?.voiceInput(didUpdateNotice: nil)
    owner.applyIfCurrent(token) {
      startTask = Task { @MainActor [weak self] in
        guard let self else { return }
        if await self.obtainMicrophoneAccess(token) {
          await self.prepareCapture(token, activatingRestart: activatingRestart)
        }
        self.owner.applyIfCurrent(token) { self.startTask = nil }
      }
    }
  }

  public func stop() async {
    guard state != .idle, state != .stopping else { return }
    guard let token = owner.current else {
      state = .idle
      return
    }
    state = .stopping
    startTask?.cancel()
    stopCapture()
    if let transcriptionTask,
      case .timedOut = await TaskTimeout.wait(transcriptionTask, seconds: Self.secondsToFinishSpeech)
    {
      logger.warning("Haas did not finish the remaining speech in time")
    }
    owner.applyIfCurrent(token) {
      finish(.idle) { delegate?.voiceInput(didUpdateStatus: nil) }
    }
  }

  public func cancel() {
    finish(.idle) { delegate?.voiceInput(didUpdateStatus: nil) }
  }

  public func discardAudioBeforeRestart() {
    guard transcriptionTask != nil else { return }
    retireTranscription()
    microphone?.stop()
  }

  private func retireTranscription() {
    resultOwner.invalidate()
    transcriptionTask?.cancel()
    transcriptionTask = nil
    samples?.finish()
    samples = nil
  }

  @discardableResult
  public func restartTranscriber() async -> Bool {
    guard !Task.isCancelled, startTask == nil else { return false }
    switch state {
    case .idle, .stopping, .error(.modelLoadFailed):
      return false
    case .listening:
      if let microphone, let token = owner.current {
        do {
          try beginTranscription(microphone: microphone, token: token)
          delegate?.voiceInputDidActivateRestart(recognitionSessionID)
          return true
        } catch {
          reportCaptureError(error)
          return false
        }
      }
      finish(.idle) {}
    case .error, .restartPreparationFailed:
      break
    }
    start(activatingRestart: true)
    guard let token = owner.current else { return false }
    await startTask?.value
    return isListening(token) && hasActiveRecognitionSession
  }

  private func isListening(_ token: AsyncOperationToken) -> Bool {
    owner.owns(token) && state == .listening && !Task.isCancelled
  }

  private func obtainMicrophoneAccess(_ token: AsyncOperationToken) async -> Bool {
    guard isListening(token) else { return false }
    switch dependencies.permissionAction() {
    case .proceed:
      return true
    case .deny:
      reportError(.microphoneAccessDenied)
      return false
    case .requestAccess:
      delegate?.voiceInput(didUpdateStatus: .requestingMicrophoneAccess)
      let granted = await dependencies.requestAccess()
      guard isListening(token) else { return false }
      delegate?.voiceInput(didUpdateStatus: nil)
      if !granted { reportError(.microphoneAccessDenied) }
      return granted && isListening(token)
    }
  }

  private func prepareCapture(_ token: AsyncOperationToken, activatingRestart: Bool) async {
    if await !recognizer.isLoaded { updateStatus(.loadingModel, token) }
    do {
      try await recognizer.load()
    } catch {
      if isListening(token) { reportError(.modelLoadFailed(description: error.localizedDescription)) }
      return
    }
    guard isListening(token) else { return }
    updateStatus(nil, token)
    await delegate?.voiceInputWillStartCapture()
    guard isListening(token) else { return }
    owner.applyIfCurrent(token) { startCapture(token, activatingRestart: activatingRestart) }
  }

  private func startCapture(_ token: AsyncOperationToken, activatingRestart: Bool) {
    do {
      let input = try dependencies.audioInput(deviceUID)
      delegate?.voiceInput(didUpdateNotice: input.notice)
      guard isListening(token) else { return }
      audioInputAcquisitionID = audioInputExclusiveAccess.acquire()
      microphone = input.microphone
      try beginTranscription(microphone: input.microphone, token: token)
      delegate?.voiceInputDidStartCapture()
      if activatingRestart { delegate?.voiceInputDidActivateRestart(recognitionSessionID) }
    } catch {
      reportCaptureError(error)
    }
  }

  private func reportCaptureError(_ error: any Error) {
    reportError(
      (error as? VoiceInputEngineError) ?? .audioEngineStartFailed(description: error.localizedDescription))
  }

  private func beginTranscription(microphone: any SpeechMicrophoneCapturing, token: AsyncOperationToken) throws {
    discardAudioBeforeRestart()
    let (stream, continuation) = AsyncStream<[Float]>.makeStream()
    let resultToken = resultOwner.begin()
    let deliver = try audioDelivery(format: microphone.format, samples: continuation, token: resultToken)
    recognitionSessionID = UUID()
    progress = HaasSpeechProgress()
    hasReportedAudioConversionFailure = false
    samples = continuation
    try microphone.start(deliver: deliver)
    let lookahead = settings.haasLookahead
    startTranscription(stream, lookahead: lookahead, token: token, resultToken: resultToken)
  }

  private func audioDelivery(
    format: AVAudioFormat, samples: AsyncStream<[Float]>.Continuation, token: AsyncOperationToken
  ) throws -> @Sendable (AVAudioPCMBuffer) -> Void {
    guard let monoFormat = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1) else {
      throw VoiceInputEngineError.noCompatibleAudioFormat
    }
    let converter = try SpeechAudioConverter(input: format, output: monoFormat)
    let sound = MicrophoneSoundMonitor(format: format)
    return { [weak self] buffer in
      let heard = sound.observe(buffer)
      if heard != .init() {
        Task { await self?.report(heard, token) }
      }
      switch converter.convert(buffer) {
      case .audio(let output):
        guard let channel = output.floatChannelData?[0] else { return }
        samples.yield(Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength))))
      case .noOutput:
        break
      case .failure:
        Task { await self?.reportAudioConversionFailure(token) }
      }
    }
  }

  private func report(_ heard: MicrophoneSoundMonitor.Observation, _ token: AsyncOperationToken) {
    guard state == .listening else { return }
    resultOwner.applyIfCurrent(token) {
      if heard.isFirstSound { delegate?.voiceInputDidReceiveFirstSound() }
      if heard.hearsVoice { delegate?.voiceInputDidHearVoice() }
    }
  }

  private func startTranscription(
    _ stream: AsyncStream<[Float]>, lookahead: HaasLookahead, token: AsyncOperationToken, resultToken: AsyncOperationToken
  ) {
    let recognizer = recognizer
    transcriptionTask = Task { @MainActor [weak self] in
      let failure: VoiceInputEngineError
      do {
        try await recognizer.transcribe(stream, lookahead: lookahead) { [weak self] update in
          await self?.receive(update, resultToken)
        }
        failure = .recognitionEnded
      } catch {
        failure = .recognitionError(description: error.localizedDescription)
      }
      guard let self, self.isListening(token) else { return }
      self.resultOwner.applyIfCurrent(resultToken) { self.reportError(failure) }
    }
  }

  private func updateStatus(_ status: VoiceInputEngineStatus?, _ token: AsyncOperationToken) {
    owner.applyIfCurrent(token) { delegate?.voiceInput(didUpdateStatus: status) }
  }

  private func receive(_ update: HaasUpdate, _ token: AsyncOperationToken) {
    guard resultOwner.owns(token), state == .listening || state == .stopping else { return }
    let delivery = progress.receive(update)
    for final in delivery.finals {
      resultOwner.applyIfCurrent(token) { delegate?.voiceInput(didFinalize: final) }
    }
    if let preview = delivery.preview {
      resultOwner.applyIfCurrent(token) { delegate?.voiceInput(didUpdateVolatile: preview) }
    }
  }

  private func reportAudioConversionFailure(_ token: AsyncOperationToken) {
    guard resultOwner.owns(token), state == .listening, !hasReportedAudioConversionFailure else { return }
    hasReportedAudioConversionFailure = true
    delegate?.voiceInput(didUpdateNotice: .audioConversionFailure)
  }

  private func reportError(_ error: VoiceInputEngineError) {
    logger.error("Haas recognition stopped with an error")
    finish(.error(error)) {
      delegate?.voiceInput(didUpdateStatus: nil)
      delegate?.voiceInput(didUpdateNotice: nil)
      delegate?.voiceInput(didEncounterError: error)
    }
  }

  private func stopCapture() {
    if let microphone {
      delegate?.voiceInputWillStopCapture()
      microphone.stop()
      microphone.returnHeadsetToPlayback()
    }
    microphone = nil
    samples?.finish()
    if let id = audioInputAcquisitionID {
      audioInputAcquisitionID = nil
      audioInputExclusiveAccess.release(id)
    }
  }

  private func finish(_ finalState: VoiceInputState, notify: () -> Void) {
    owner.invalidate()
    startTask?.cancel()
    startTask = nil
    retireTranscription()
    stopCapture()
    state = finalState
    notify()
  }
}
