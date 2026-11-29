import Foundation
import KoechoCore

@testable import Koecho

@MainActor
final class MockVoiceInputEngine: VoiceInputEngine {
  private(set) var state: VoiceInputState = .idle
  weak var delegate: (any VoiceInputDelegate)?

  var startCallCount = 0
  var stopCallCount = 0
  var cancelCallCount = 0
  var onStop: (() async -> Void)?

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
  private(set) var state: VoiceInputState = .idle
  weak var delegate: (any VoiceInputDelegate)?

  var onRestart: (() async -> Void)?
  var restartResult = true
  var stopCallCount = 0
  var restartTranscriberCallCount = 0

  func start() {
    state = .listening
  }

  func stop() async {
    stopCallCount += 1
    state = .stopping
    state = .idle
  }

  func cancel() {
    state = .idle
  }

  @discardableResult
  func restartTranscriber() async -> Bool {
    restartTranscriberCallCount += 1
    await onRestart?()
    return restartResult
  }
}
