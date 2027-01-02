import AVFoundation
import Foundation
import KoechoCore
import KoechoTestSupport
import Testing

@testable import KoechoPlatform

@MainActor
struct HaasVoiceInputEngineTests {
  @Test func dotsWaitForLateTextOnlyWithStandardRecognition() {
    let haas = HaasVoiceInputEngine(
      deviceUID: nil, recognizer: ControlledHaasRecognizer(),
      settings: VoiceInputSettings(defaults: TemporaryDefaultsSuite().open()),
      audioInputExclusiveAccess: AudioInputExclusiveAccess(), dependencies: .init())
    let standard = SpeechAnalyzerEngine(locale: Locale(identifier: "ja-JP"))
    #expect(haas.continuedVoiceBeforeTextIsLate == .zero)
    #expect(standard.continuedVoiceBeforeTextIsLate > .zero)
  }

  @Test(.timeLimit(.minutes(1)))
  func editDiscardsOldAudioAndLateResultsButKeepsNewSpeech() async throws {
    let recognizer = ControlledHaasRecognizer()
    let microphone = HaasTestMicrophone()
    let recorder = SpeechResultRecorder()
    let access = AudioInputExclusiveAccess()
    let engine = HaasVoiceInputEngine(
      deviceUID: nil, recognizer: recognizer, settings: VoiceInputSettings(defaults: TemporaryDefaultsSuite().open()),
      audioInputExclusiveAccess: access,
      dependencies: .init(
        permissionAction: { .proceed },
        audioInput: { _ in .init(microphone: microphone, notice: nil) }))
    engine.delegate = recorder
    defer { engine.cancel() }

    var sessions = recognizer.sessions.stream.makeAsyncIterator()
    engine.start()
    let first = try #require(await sessions.next())
    let oldDelivery = try #require(microphone.deliver)
    oldDelivery(try microphone.buffer(0.25))
    await first.update(HaasUpdate(committed: [], open: "表示済み"))
    #expect(recorder.volatileTexts == ["表示済み"])

    engine.discardAudioBeforeRestart()
    oldDelivery(try microphone.buffer(0.5))
    await first.update(HaasUpdate(committed: ["古い結果"], open: "古い途中結果"))
    try #require(await engine.restartTranscriber())
    let second = try #require(await sessions.next())
    await first.update(HaasUpdate(committed: ["遅れて届いた結果"], open: ""))
    let newDelivery = try #require(microphone.deliver)
    newDelivery(try microphone.buffer(0.75))
    await second.update(HaasUpdate(committed: ["新しい結果"], open: ""))

    #expect(recorder.volatileTexts == ["表示済み"])
    #expect(recorder.finalTexts == ["新しい結果"])
    var audio = second.audio.makeAsyncIterator()
    #expect(await audio.next() == [0.75])
    #expect(await recognizer.loadCount == 1)
    engine.cancel()
    #expect(!access.isInUse)
    #expect(engine.state == .idle)
  }

  @Test(.timeLimit(.minutes(1)))
  func changedLookaheadAppliesToTheNextSessionUsingTheSameRecognizer() async throws {
    let settings = VoiceInputSettings(defaults: TemporaryDefaultsSuite().open())
    let recorder = SpeechResultRecorder()
    let recognizer = ControlledHaasRecognizer()
    let microphone = HaasTestMicrophone()
    let engine = HaasVoiceInputEngine(
      deviceUID: nil, recognizer: recognizer, settings: settings,
      audioInputExclusiveAccess: AudioInputExclusiveAccess(),
      dependencies: .init(
        permissionAction: { .proceed },
        audioInput: { _ in .init(microphone: microphone, notice: nil) }))
    defer { engine.cancel() }

    var sessions = recognizer.sessions.stream.makeAsyncIterator()
    engine.start()
    let first = try #require(await sessions.next())
    #expect(first.lookahead == .standard)
    engine.delegate = recorder
    settings.haasLookahead = .short
    await first.update(HaasUpdate(committed: [], open: "現在の聞き取り"))
    #expect(recorder.volatileTexts == ["現在の聞き取り"])

    try #require(await engine.restartTranscriber())
    #expect(await sessions.next()?.lookahead == .short)
    #expect(await recognizer.loadCount == 1)

    engine.cancel()
    settings.haasLookahead = .long
    engine.start()
    #expect(await sessions.next()?.lookahead == .long)
  }

  @Test(.timeLimit(.minutes(1)))
  func voiceIsReportedBeforeTheRecognizerReturnsText() async throws {
    let recognizer = ControlledHaasRecognizer()
    let microphone = HaasTestMicrophone()
    let recorder = SpeechResultRecorder()
    let engine = HaasVoiceInputEngine(
      deviceUID: nil, recognizer: recognizer, settings: VoiceInputSettings(defaults: TemporaryDefaultsSuite().open()),
      audioInputExclusiveAccess: AudioInputExclusiveAccess(),
      dependencies: .init(
        permissionAction: { .proceed },
        audioInput: { _ in .init(microphone: microphone, notice: nil) }))
    engine.delegate = recorder
    defer { engine.cancel() }

    var sessions = recognizer.sessions.stream.makeAsyncIterator()
    engine.start()
    _ = try #require(await sessions.next())
    let deliver = try #require(microphone.deliver)
    deliver(try microphone.buffer(0.1, count: 8000))

    var heardVoices = recorder.heardVoices.stream.makeAsyncIterator()
    await heardVoices.next()
    #expect(recorder.firstSoundCount == 1)
    #expect(recorder.volatileTexts.isEmpty)
  }
}

@MainActor
final class HaasTestMicrophone: SpeechMicrophoneCapturing {
  let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
  private(set) var deliver: (@Sendable (AVAudioPCMBuffer) -> Void)?

  func start(deliver: @escaping @Sendable (AVAudioPCMBuffer) -> Void) { self.deliver = deliver }
  func stop() { deliver = nil }
  func returnHeadsetToPlayback() {}

  func buffer(_ sample: Float, count: AVAudioFrameCount = 1) throws -> AVAudioPCMBuffer {
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count))
    buffer.frameLength = count
    buffer.floatChannelData?[0].update(repeating: sample, count: Int(count))
    return buffer
  }
}

private actor ControlledHaasRecognizer: HaasRecognizing {
  struct Session: Sendable {
    let audio: AsyncStream<[Float]>
    let lookahead: HaasLookahead
    let update: @Sendable (HaasUpdate) async -> Void
  }

  nonisolated let sessions = AsyncStream.makeStream(of: Session.self)
  private(set) var loadCount = 0
  var isLoaded: Bool { loadCount > 0 }

  func load() async throws { loadCount += 1 }

  func transcribe(
    _ audio: AsyncStream<[Float]>, lookahead: HaasLookahead, onUpdate: @escaping @Sendable (HaasUpdate) async -> Void
  ) async throws {
    sessions.continuation.yield(Session(audio: audio, lookahead: lookahead, update: onUpdate))
    try await Task.sleep(for: .seconds(30))
  }
}
