import Foundation
import KoechoCore

@testable import Koecho

@MainActor
final class MockVoiceInputEngine: VoiceInputEngine {
  var continuedVoiceBeforeTextIsLate = Duration.zero
  private(set) var state: VoiceInputState = .idle
  weak var delegate: (any VoiceInputDelegate)?

  var startCallCount = 0
  var stopCallCount = 0
  var cancelCallCount = 0
  var onStop: (() async -> Void)?

  func emitVolatile(_ text: String) {
    delegate?.voiceInput(didUpdateVolatile: text)
  }

  func emitFinal(_ text: String) {
    delegate?.voiceInput(didFinalize: text)
  }

  func start() {
    startCallCount += 1
    state = .listening
  }

  func stop() async {
    stopCallCount += 1
    guard state != .stopping else { return }
    state = .stopping
    await onStop?()
    state = .idle
  }

  func cancel() {
    cancelCallCount += 1
    state = .idle
  }
}

@MainActor
final class MockRestartableVoiceInputEngine: VoiceInputEngine, TranscriberRestartable {
  var continuedVoiceBeforeTextIsLate = Duration.zero
  private(set) var state: VoiceInputState = .idle
  weak var delegate: (any VoiceInputDelegate)?

  var hasActiveRecognitionSession: Bool { state == .listening || state == .stopping }
  private(set) var recognitionSessionID = UUID()
  var onRestart: (() async -> Void)?
  var onStop: (() async -> Void)?

  func activateNewSession() {
    recognitionSessionID = UUID()
    delegate?.voiceInputDidActivateRestart(recognitionSessionID)
  }
  var restartResult = true
  var startError: VoiceInputEngineError?
  var restartPreparationError: VoiceInputEngineError?
  var stopCallCount = 0
  var restartTranscriberCallCount = 0

  func start() {
    if let startError {
      emitError(startError)
      return
    }
    state = .listening
  }

  func emitError(_ error: VoiceInputEngineError) {
    state = .error(error)
    delegate?.voiceInput(didEncounterError: error)
  }

  func stop() async {
    stopCallCount += 1
    state = .stopping
    await onStop?()
    state = .idle
  }

  func cancel() {
    state = .idle
  }

  func discardAudioBeforeRestart() {}

  @discardableResult
  func restartTranscriber() async -> Bool {
    restartTranscriberCallCount += 1
    let originalSession = recognitionSessionID
    if case .restartPreparationFailed = state { state = .listening }
    await onRestart?()
    guard !Task.isCancelled, restartResult else { return false }
    if let restartPreparationError {
      state = .restartPreparationFailed(restartPreparationError)
      delegate?.voiceInput(didEncounterError: restartPreparationError)
      return false
    }
    state = .listening
    if recognitionSessionID == originalSession { activateNewSession() }
    return true
  }
}
