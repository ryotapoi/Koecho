import Foundation
import HaasRecognition
import KoechoCore
import KoechoTestSupport
import Testing

@testable import KoechoPlatform

private let installedModels = HaasModel.allCases.filter(\.isInstalled)

@MainActor
@Suite(.serialized, .timeLimit(.minutes(2)))
struct HaasFileTests {
  @Test(arguments: installedModels)
  func stopDeliversFinalSpeechAndReleasesAudioInput(model: HaasModel) async throws {
    let fixture = SpeechAudioFixture.sightseeing
    let input = try OfflineSpeechInput(fixture.fileURL())
    let access = AudioInputExclusiveAccess()
    let engine = makeEngine(input: input, access: access, recognizer: model.recognizer)
    let recorder = SpeechResultRecorder()
    engine.delegate = recorder
    defer { engine.cancel() }

    engine.start()
    await engine.startTask?.value
    try #require(input.isRunning && engine.state == .listening)
    #expect(access.isInUse)
    try await input.play()
    let receivedPreview = try await waitForCondition(timeout: .seconds(60)) {
      recorder.volatileTexts.contains { !$0.isEmpty } || !recorder.errors.isEmpty
    }
    #expect(receivedPreview)
    await engine.stop()

    #expect(fixture.occursOnceInOrder(in: recorder.finalTexts.joined()))
    #expect(recorder.errors.isEmpty)
    #expect(recorder.notices.compactMap { $0 }.isEmpty)
    #expect(engine.state == .idle)
    #expect(!access.isInUse)
  }

  @Test(.enabled(if: installedModels == HaasModel.allCases))
  func switchingModelsReleasesTheOther() async throws {
    try await HaasRecognizer.fp16.load()
    await HaasRecognizer.int8.releaseOtherModels()
    #expect(await !HaasRecognizer.fp16.isLoaded)
    try await HaasRecognizer.fp16.load()
    #expect(await HaasRecognizer.fp16.isLoaded)
  }

  @Test func missingModelIsReportedAndEditingDoesNotRetry() async throws {
    let input = try OfflineSpeechInput(SpeechAudioFixture.sightseeing.fileURL())
    let missing = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let access = AudioInputExclusiveAccess()
    let engine = makeEngine(input: input, access: access, recognizer: HaasRecognizer(directory: missing, computeUnits: .cpuOnly))
    let recorder = SpeechResultRecorder()
    engine.delegate = recorder
    engine.start()
    #expect(try await waitForCondition { !recorder.errors.isEmpty })
    guard case .modelLoadFailed = try #require(recorder.errors.first) else {
      Issue.record("Unexpected error: \(recorder.errors)")
      return
    }
    #expect(!(await engine.restartTranscriber()))
    #expect(!access.isInUse)
  }

  private func makeEngine(
    input: OfflineSpeechInput, access: AudioInputExclusiveAccess, recognizer: HaasRecognizer
  ) -> HaasVoiceInputEngine {
    HaasVoiceInputEngine(
      deviceUID: nil, recognizer: recognizer, audioInputExclusiveAccess: access,
      dependencies: .init(
        permissionAction: { .proceed },
        audioInput: { engine, _ in .init(format: try input.configure(engine), notice: nil) }))
  }
}
