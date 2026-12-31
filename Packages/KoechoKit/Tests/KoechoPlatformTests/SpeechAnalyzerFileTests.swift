import Foundation
import KoechoTestSupport
import Testing

@testable import KoechoPlatform

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct SpeechAnalyzerFileTests {
  @Test func stopDeliversFinalSpeechAndReleasesAudioInput() async throws {
    let fixture = SpeechAudioFixture.sightseeing
    let input = try OfflineSpeechInput(fixture.fileURL())
    let access = AudioInputExclusiveAccess()
    let engine = makeEngine(input: input, access: access)
    let recorder = SpeechResultRecorder()
    engine.delegate = recorder
    defer { engine.cancel() }

    engine.start()
    try await requireRunning(input, engine: engine)
    #expect(access.isInUse)
    try await input.play()
    let receivedPreview = try await waitForCondition {
      recorder.volatileTexts.contains { !$0.isEmpty } || !recorder.errors.isEmpty
    }
    #expect(receivedPreview && recorder.volatileTexts.contains { !$0.isEmpty })
    await engine.stop()

    let transcript = recorder.finalTexts.joined()
    #expect(fixture.occursOnceInOrder(in: transcript))
    #expect(recorder.errors.isEmpty)
    #expect(recorder.notices.compactMap { $0 }.isEmpty)
    #expect(engine.state == .idle)
    #expect(!access.isInUse)
  }

  @Test func restartRecognizesNewFileWithoutDeliveringOldSpeech() async throws {
    let first = SpeechAudioFixture.sightseeing
    let second = SpeechAudioFixture.trainTrip
    let input = try OfflineSpeechInput(first.fileURL())
    let nextFile = try second.fileURL()
    let engine = makeEngine(input: input, access: AudioInputExclusiveAccess())
    let recorder = SpeechResultRecorder()
    engine.delegate = recorder
    defer { engine.cancel() }

    engine.start()
    try await requireRunning(input, engine: engine)
    try await input.play()
    let firstWord = try #require(first.words.first)
    let firstSpeechArrived = try await waitForCondition {
      (recorder.finalTexts + recorder.volatileTexts).contains { $0.contains(firstWord) }
        || !recorder.errors.isEmpty
    }
    try #require(firstSpeechArrived && recorder.errors.isEmpty)

    let sessionBeforeRestart = engine.recognitionSessionID
    let previousFinals = recorder.finalTexts.count
    let previousPreviews = recorder.volatileTexts.count
    try input.prepare(nextFile)
    try #require(await engine.restartTranscriber())
    #expect(engine.recognitionSessionID != sessionBeforeRestart)
    try await input.play()
    await engine.stop()

    let newFinals = recorder.finalTexts.dropFirst(previousFinals).joined()
    let newPreviews = recorder.volatileTexts.dropFirst(previousPreviews)
    #expect(second.occursOnceInOrder(in: newFinals))
    for word in first.words {
      #expect(!newFinals.contains(word))
      #expect(!newPreviews.contains { $0.contains(word) })
    }
    #expect(recorder.errors.isEmpty)
    #expect(recorder.notices.compactMap { $0 }.isEmpty)
  }

  private func makeEngine(
    input: OfflineSpeechInput, access: AudioInputExclusiveAccess
  ) -> SpeechAnalyzerEngine {
    SpeechAnalyzerEngine(
      locale: Locale(identifier: "ja-JP"), deviceUID: nil,
      verificationCache: SpeechModelVerificationCache(), audioInputExclusiveAccess: access,
      dependencies: .init(
        permissionAction: { .proceed },
        audioInput: { _ in .init(microphone: input, notice: nil) }))
  }

  private func requireRunning(_ input: OfflineSpeechInput, engine: SpeechAnalyzerEngine) async throws {
    let ready = try await waitForCondition {
      (input.isRunning && engine.startTask == nil) || engine.state != .listening
    }
    try #require(ready && input.isRunning && engine.state == .listening)
  }
}

extension OfflineSpeechInput: SpeechMicrophoneCapturing {}
