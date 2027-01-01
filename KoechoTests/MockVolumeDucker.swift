import KoechoPlatform

@testable import Koecho

@MainActor
final class MockVolumeDucker: VolumeDucking {
  var duckCallCount = 0
  var restoreCallCount = 0
  var finishRestoringCallCount = 0
  var captureWillStartCallCount = 0
  var captureEvents: [Bool] = []

  func openPanel(voiceInputEnabled: Bool) {
    if voiceInputEnabled { duckCallCount += 1 }
  }

  func setVoiceInputEnabled(_ enabled: Bool) {
    if enabled {
      duckCallCount += 1
    } else {
      restoreCallCount += 1
    }
  }

  func restore() {
    restoreCallCount += 1
  }

  func finishRestoring() async {
    finishRestoringCallCount += 1
  }

  func captureWillStart() async {
    captureWillStartCallCount += 1
  }

  func captureDidStart() {
    captureEvents.append(true)
  }

  func captureWillStop() {
    captureEvents.append(false)
  }
}
