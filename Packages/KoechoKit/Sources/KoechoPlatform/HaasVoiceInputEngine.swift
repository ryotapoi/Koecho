@preconcurrency import AVFoundation
import HaasRecognition
import KoechoCore
import os

public enum HaasModel: CaseIterable, Sendable {
  case fp16
  case int8

  var recognizer: HaasRecognizer {
    switch self {
    case .fp16: .fp16
    case .int8: .int8
    }
  }

  var isInstalled: Bool { FileManager.default.fileExists(atPath: recognizer.directory.path) }
}

@MainActor
public final class HaasVoiceInputEngine: VoiceInputEngine, TranscriberRestartable, PreviewCapturing {
  private static let secondsToFinishSpeech = 5.0

  private let logger = Logger(subsystem: Logger.koechoSubsystem, category: "HaasVoiceInputEngine")
  private let deviceUID: String?
  private let audioInputExclusiveAccess: AudioInputExclusiveAccess
  private let recognizer: HaasRecognizer
  private let dependencies: Dependencies
  public private(set) var state: VoiceInputState = .idle
  public private(set) var recognitionSessionID = UUID()
  public var hasActiveRecognitionSession: Bool { transcriptionTask != nil }
  public weak var delegate: (any VoiceInputDelegate)?

  private var owner = AsyncOperationOwner()
  private(set) var startTask: Task<Void, Never>?
  private var transcriptionTask: Task<Void, Never>?
  private var audioEngine: AVAudioEngine?
  private var samples: AsyncStream<[Float]>.Continuation?
  private var audioInputAcquisitionID: UUID?
  private var hasAudioTap = false
  private var hasReportedAudioConversionFailure = false
  private var progress = HaasSpeechProgress()

  struct Dependencies {
    var permissionAction: @MainActor () -> MicrophonePermissionRule.Action = {
      MicrophonePermissionRule.action(for: AVCaptureDevice.authorizationStatus(for: .audio))
    }
    var requestAccess: @MainActor () async -> Bool = { await AVCaptureDevice.requestAccess(for: .audio) }
    var audioInput: @MainActor (AVAudioEngine, String?) throws -> SpeechAnalyzerEngine.AudioInputConfiguration =
      SpeechAnalyzerEngine.configureAudioInput
  }

  public convenience init(deviceUID: String?, model: HaasModel) {
    self.init(
      deviceUID: deviceUID, recognizer: model.recognizer, audioInputExclusiveAccess: .shared, dependencies: Dependencies())
  }

  init(
    deviceUID: String?, recognizer: HaasRecognizer, audioInputExclusiveAccess: AudioInputExclusiveAccess,
    dependencies: Dependencies
  ) {
    self.deviceUID = deviceUID
    self.recognizer = recognizer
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
          self.startCapture(token, activatingRestart: activatingRestart)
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

  public func previewWasCaptured() {
    progress.capturePreview()
    recognitionSessionID = UUID()
  }

  @discardableResult
  public func restartTranscriber() async -> Bool {
    guard !Task.isCancelled, startTask == nil else { return false }
    switch state {
    case .idle, .stopping, .error(.modelLoadFailed):
      return false
    case .listening:
      if audioEngine?.isRunning == true {
        delegate?.voiceInputDidActivateRestart(recognitionSessionID)
        showPreviewAfterCallerFinishesRestart()
        return true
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

  private func showPreviewAfterCallerFinishesRestart() {
    guard let token = owner.current else { return }
    Task { @MainActor [weak self] in
      guard let self, self.isListening(token), !self.progress.preview.isEmpty else { return }
      self.delegate?.voiceInput(didUpdateVolatile: self.progress.preview)
    }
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

  private func startCapture(_ token: AsyncOperationToken, activatingRestart: Bool) {
    guard isListening(token) else { return }
    let audioEngine = AVAudioEngine()
    self.audioEngine = audioEngine
    do {
      let input = try dependencies.audioInput(audioEngine, deviceUID)
      delegate?.voiceInput(didUpdateNotice: input.notice)
      guard isListening(token) else { return }
      audioInputAcquisitionID = audioInputExclusiveAccess.acquire()
      let (stream, continuation) = AsyncStream<[Float]>.makeStream()
      samples = continuation
      try installAudioTap(on: audioEngine, format: input.format, samples: continuation, token: token)
      try audioEngine.start()
      progress = HaasSpeechProgress()
      hasReportedAudioConversionFailure = false
      recognitionSessionID = UUID()
      startTranscription(stream, token: token)
      if activatingRestart { delegate?.voiceInputDidActivateRestart(recognitionSessionID) }
    } catch {
      reportError(
        (error as? VoiceInputEngineError) ?? .audioEngineStartFailed(description: error.localizedDescription))
    }
  }

  private func installAudioTap(
    on audioEngine: AVAudioEngine, format: AVAudioFormat, samples: AsyncStream<[Float]>.Continuation,
    token: AsyncOperationToken
  ) throws {
    guard let monoFormat = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1) else {
      throw VoiceInputEngineError.noCompatibleAudioFormat
    }
    let converter = try SpeechAudioConverter(input: format, output: monoFormat)
    let inputNode = audioEngine.inputNode
    let reportFailure: @Sendable () async -> Void = { [weak self] in
      await self?.reportAudioConversionFailure(token)
    }
    try inputNode.installAudioTap(onBus: 0, bufferSize: 4096, format: format) { @Sendable buffer, _ in
      switch converter.convert(AVAudioPCMBuffer(copying: buffer)) {
      case .audio(let output):
        guard let channel = output.floatChannelData?[0] else { return }
        samples.yield(Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength))))
      case .noOutput:
        break
      case .failure:
        Task { await reportFailure() }
      }
    }
    hasAudioTap = true
    guard inputNode.outputFormat(forBus: 0) == format else {
      throw VoiceInputEngineError.audioFormatConversionNotSupported
    }
  }

  private func startTranscription(_ stream: AsyncStream<[Float]>, token: AsyncOperationToken) {
    let recognizer = recognizer
    transcriptionTask = Task { @MainActor [weak self] in
      await recognizer.releaseOtherModels()
      if await !recognizer.isLoaded { self?.updateStatus(.loadingModel, token) }
      let failure: VoiceInputEngineError
      do {
        try await recognizer.load()
        self?.updateStatus(nil, token)
        do {
          try await recognizer.transcribe(stream) { [weak self] update in
            await self?.receive(update, token)
          }
          failure = .recognitionEnded
        } catch {
          failure = .recognitionError(description: error.localizedDescription)
        }
      } catch {
        failure = .modelLoadFailed(description: error.localizedDescription)
      }
      guard let self, self.isListening(token) else { return }
      self.owner.applyIfCurrent(token) { self.reportError(failure) }
    }
  }

  private func updateStatus(_ status: VoiceInputEngineStatus?, _ token: AsyncOperationToken) {
    owner.applyIfCurrent(token) { delegate?.voiceInput(didUpdateStatus: status) }
  }

  private func receive(_ update: HaasUpdate, _ token: AsyncOperationToken) {
    guard owner.owns(token), state == .listening || state == .stopping else { return }
    let delivery = progress.receive(update)
    for final in delivery.finals {
      owner.applyIfCurrent(token) { delegate?.voiceInput(didFinalize: final) }
    }
    if let preview = delivery.preview {
      owner.applyIfCurrent(token) { delegate?.voiceInput(didUpdateVolatile: preview) }
    }
  }

  private func reportAudioConversionFailure(_ token: AsyncOperationToken) {
    guard isListening(token), !hasReportedAudioConversionFailure else { return }
    hasReportedAudioConversionFailure = true
    delegate?.voiceInput(didUpdateNotice: .audioConversionFailure)
  }

  private func reportError(_ error: VoiceInputEngineError) {
    logger.error("\(String(describing: error), privacy: .public)")
    finish(.error(error)) {
      delegate?.voiceInput(didUpdateStatus: nil)
      delegate?.voiceInput(didUpdateNotice: nil)
      delegate?.voiceInput(didEncounterError: error)
    }
  }

  private func stopCapture() {
    if let audioEngine {
      if hasAudioTap { audioEngine.inputNode.removeTap(onBus: 0) }
      audioEngine.stop()
    }
    hasAudioTap = false
    samples?.finish()
  }

  private func finish(_ finalState: VoiceInputState, notify: () -> Void) {
    owner.invalidate()
    startTask?.cancel()
    startTask = nil
    transcriptionTask?.cancel()
    transcriptionTask = nil
    stopCapture()
    audioEngine = nil
    samples = nil
    let acquisitionID = audioInputAcquisitionID
    audioInputAcquisitionID = nil
    state = finalState
    if let acquisitionID { audioInputExclusiveAccess.release(acquisitionID) }
    notify()
  }
}
