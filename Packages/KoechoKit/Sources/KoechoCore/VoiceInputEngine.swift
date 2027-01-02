import Foundation

public enum VoiceInputState: Equatable, Sendable {
  case idle
  case listening
  case stopping
  case error(VoiceInputEngineError)
  case restartPreparationFailed(VoiceInputEngineError)
}

public enum VoiceInputEngineStatus: Sendable, Equatable {
  case requestingMicrophoneAccess
  case downloadingModel
  case loadingModel
}

public enum VoiceInputEngineNotice: Sendable, Equatable {
  case microphoneFallback
  case audioConversionFailure
}

public enum VoiceInputEngineError: Error, Sendable, Equatable {
  case microphoneAccessDenied
  case modelDownloadFailed(description: String)
  case modelLoadFailed(description: String)
  case noAudioInputDevice
  case noCompatibleAudioFormat
  case audioFormatConversionNotSupported
  case audioEngineStartFailed(description: String)
  case recognitionRestartTimedOut
  case recognitionEnded
  case recognitionError(description: String)
}

@MainActor
public protocol VoiceInputEngine: AnyObject {
  var state: VoiceInputState { get }
  var delegate: (any VoiceInputDelegate)? { get set }
  func start()
  func stop() async
  func cancel()
}

@MainActor
public protocol TranscriberRestartable: AnyObject {
  var hasActiveRecognitionSession: Bool { get }
  var recognitionSessionID: UUID { get }
  @discardableResult
  func restartTranscriber() async -> Bool
}

@MainActor
public protocol TranscriberRestartBoundary: AnyObject {
  func discardAudioBeforeRestart()
}

@MainActor
public protocol VoiceInputDelegate: AnyObject {
  func voiceInput(didFinalize text: String)
  func voiceInput(didUpdateVolatile text: String)
  func voiceInputDidAdvancePastPreview()
  func voiceInputDidActivateRestart(_ session: UUID)
  func voiceInputWillStartCapture() async
  func voiceInputDidStartCapture()
  func voiceInputDidReceiveFirstSound()
  func voiceInputDidHearVoice()
  func voiceInputWillStopCapture()
  func voiceInput(didEncounterError error: VoiceInputEngineError)
  func voiceInput(didUpdateStatus status: VoiceInputEngineStatus?)
  func voiceInput(didUpdateNotice notice: VoiceInputEngineNotice?)
}
