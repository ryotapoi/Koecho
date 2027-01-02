@preconcurrency import AVFoundation
import Foundation
import KoechoCore
import Speech
import Testing

@testable import KoechoPlatform

@MainActor
@Suite(.serialized)
struct SpeechAnalyzerEngineTests {
  @Test func idleCancelAndStopRemainIdle() async {
    let engine = SpeechAnalyzerEngine(locale: Locale(identifier: "ja-JP"))
    #expect(engine.state == .idle)
    engine.cancel()
    #expect(engine.state == .idle)
    await engine.stop()
    #expect(engine.state == .idle)
  }

  @Test func cancelFromListeningGoesToIdle() {
    let engine = SpeechAnalyzerEngine(locale: Locale(identifier: "ja-JP"))
    engine.start()
    #expect(engine.state == .listening)
    #expect(!engine.hasActiveRecognitionSession)
    engine.cancel()
    #expect(engine.state == .idle)
  }

  @Test(arguments: [false, true])
  func distinguishesExtendedFinalFromNextAudioRange(startsAtPreviewEnd: Bool) {
    var progress = SpeechResultProgress()
    let preview = CMTimeRange(start: .zero, duration: CMTime(value: 2, timescale: 2))
    let result = CMTimeRange(
      start: CMTime(value: startsAtPreviewEnd ? 3 : 0, timescale: 3),
      duration: CMTime(value: 7, timescale: 3))

    let firstResultAdvances = progress.advance(to: preview, isFinal: false)
    let finalAdvances = progress.advance(to: result, isFinal: true)
    let next = CMTimeRange(start: result.end, duration: preview.duration)
    let nextResultAdvances = progress.advance(to: next, isFinal: true)
    #expect(!firstResultAdvances)
    #expect(finalAdvances == startsAtPreviewEnd)
    #expect(!nextResultAdvances)
  }
}

@MainActor
final class SpeechResultRecorder: VoiceInputDelegate {
  var statuses: [VoiceInputEngineStatus?] = []
  var errors: [VoiceInputEngineError] = []
  var onError: ((VoiceInputEngineError) -> Void)?
  var notices: [VoiceInputEngineNotice?] = []
  var activatedRestarts: [UUID] = []
  func voiceInput(didUpdateNotice notice: VoiceInputEngineNotice?) { notices.append(notice) }
  var finalTexts: [String] = []
  func voiceInput(didFinalize text: String) { finalTexts.append(text) }
  var volatileTexts: [String] = []
  func voiceInput(didUpdateVolatile text: String) { volatileTexts.append(text) }
  func voiceInputDidAdvancePastPreview() {}
  func voiceInputDidActivateRestart(_ session: UUID) { activatedRestarts.append(session) }
  var onCaptureWillStart: (() async -> Void)?
  func voiceInputWillStartCapture() async { await onCaptureWillStart?() }
  var captureStarts = 0
  func voiceInputDidStartCapture() { captureStarts += 1 }
  let firstSounds = AsyncStream.makeStream(of: Void.self)
  var firstSoundCount = 0
  func voiceInputDidReceiveFirstSound() {
    firstSoundCount += 1
    firstSounds.continuation.yield()
  }
  let heardVoices = AsyncStream.makeStream(of: Void.self)
  func voiceInputDidHearVoice() { heardVoices.continuation.yield() }
  var onCaptureWillStop: (() -> Void)?
  func voiceInputWillStopCapture() { onCaptureWillStop?() }
  func voiceInput(didEncounterError error: VoiceInputEngineError) {
    errors.append(error)
    onError?(error)
  }
  func voiceInput(didUpdateStatus status: VoiceInputEngineStatus?) { statuses.append(status) }
}

private enum PreparationStage: CaseIterable, Sendable {
  case permission, model, modelDownload, captureStart, format
}

extension SpeechAnalyzerEngineTests {
  @Test(arguments: [false, true])
  func successfulModelPreparationNotifiesWithAndWithoutCachedVerification(cached: Bool) async throws {
    let locale = Locale(identifier: "ja-JP")
    let localeKey = SpeechLocale.normalizationKey(locale)
    let cache = SpeechModelVerificationCache()
    if cached {
      cache.markVerified(localeKey: localeKey, after: cache.releaseRevision)
    }
    var requests = 0
    var preparations = 0
    var dependencies = SpeechAnalyzerEngine.Dependencies()
    dependencies.permissionAction = { .proceed }
    dependencies.installationRequest = { _ in
      requests += 1
      return nil
    }
    dependencies.audioInput = { _ in throw VoiceInputEngineError.noAudioInputDevice }

    let engine = SpeechAnalyzerEngine(
      locale: locale, deviceUID: nil, verificationCache: cache,
      audioInputExclusiveAccess: AudioInputExclusiveAccess(), dependencies: dependencies,
      onModelPrepared: {
        #expect(cache.isVerified(localeKey: localeKey))
        preparations += 1
      }
    )
    defer { engine.cancel() }

    engine.start()
    await (try #require(engine.startTask)).value

    #expect(requests == (cached ? 0 : 1))
    #expect(preparations == 1)
  }

  @Test(arguments: [false, true])
  func modelCancellationFromSpeechReportsFailureAndAllowsStart(download: Bool) async throws {
    var requests = 0
    var dependencies = SpeechAnalyzerEngine.Dependencies()
    dependencies.permissionAction = { .proceed }
    dependencies.installationRequest = { _ in
      requests += 1
      guard download else { throw CancellationError() }
      return { throw CancellationError() }
    }
    dependencies.audioInput = { _ in
      Issue.record("Capture started with an unverified speech model")
      throw VoiceInputEngineError.noAudioInputDevice
    }
    let cache = SpeechModelVerificationCache()
    let locale = Locale(identifier: "ja-JP")
    let delegate = SpeechResultRecorder()
    let engine = SpeechAnalyzerEngine(
      locale: locale, deviceUID: nil, verificationCache: cache,
      audioInputExclusiveAccess: AudioInputExclusiveAccess(), dependencies: dependencies)
    engine.delegate = delegate
    defer { engine.cancel() }

    engine.start()
    await (try #require(engine.startTask)).value
    #expect(engine.state != .listening)
    #expect(delegate.statuses == (download ? [.downloadingModel, nil] : [nil]))
    #expect(delegate.errors.count == 1)
    guard case .modelDownloadFailed = try #require(delegate.errors.first) else {
      Issue.record("Expected a speech model download error")
      return
    }
    #expect(!cache.isVerified(localeKey: SpeechLocale.normalizationKey(locale)))

    engine.start()
    await (try #require(engine.startTask)).value
    #expect(requests == 2)
    #expect(delegate.errors.count == 2)
  }

  @Test(arguments: [VoiceInputEngineNotice?.none, .microphoneFallback])
  func audioInputResultPublishesNoticeWithoutUsingErrorOrStatus(
    notice: VoiceInputEngineNotice?
  ) async throws {
    let arrived = SpeechPreparationSuspension<Bool>()
    var dependencies = SpeechAnalyzerEngine.Dependencies()
    dependencies.permissionAction = { .proceed }
    dependencies.installationRequest = { _ in nil }
    dependencies.audioInput = { _ in
      .init(
        microphone: MicrophoneCaptureSpy(
          format: AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!),
        notice: notice)
    }
    dependencies.bestFormat = { _, _ in
      _ = await arrived.wait()
      return nil
    }
    let delegate = SpeechResultRecorder()
    let engine = SpeechAnalyzerEngine(
      locale: Locale(identifier: "ja-JP"), deviceUID: "selected-microphone",
      verificationCache: SpeechModelVerificationCache(),
      audioInputExclusiveAccess: AudioInputExclusiveAccess(), dependencies: dependencies)
    engine.delegate = delegate
    engine.start()
    let task = try #require(engine.startTask)
    await arrived.waitForArrival()
    #expect(delegate.notices == [nil, notice])
    #expect(delegate.errors.isEmpty)
    #expect(delegate.statuses.allSatisfy { $0 == nil })
    arrived.resume(returning: true)
    await task.value
    #expect(delegate.errors == [.noCompatibleAudioFormat])
    #expect(delegate.notices.last == .some(nil))
    engine.cancel()
  }

  @Test(arguments: PreparationStage.allCases, [(false, false), (false, true), (true, false), (true, true)])
  fileprivate func endedPreparationCannotStartOrOverwriteNextStart(
    stage: PreparationStage, ending: (stop: Bool, fail: Bool)
  ) async throws {
    let (stop, fail) = ending
    let oldWait = SpeechPreparationSuspension<Bool>()
    let nextWait = SpeechPreparationSuspension<Bool>()
    let delegate = SpeechResultRecorder()
    let access = AudioInputExclusiveAccess()
    var acquires = 0
    var monitorIDOwner = AsyncOperationOwner()
    let monitorID = monitorIDOwner.begin()
    access.markAsActive(id: monitorID) { acquires += 1 }
    var permissionCalls = 0
    var modelCalls = 0
    var inputCalls = 0
    var formatCalls = 0
    weak var microphone: MicrophoneCaptureSpy?
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1))
    var dependencies = SpeechAnalyzerEngine.Dependencies()
    dependencies.permissionAction = { .requestAccess }
    dependencies.requestAccess = {
      permissionCalls += 1
      if permissionCalls > 1 { return await nextWait.wait() }
      if stage == .permission { return await oldWait.wait() }
      return true
    }
    dependencies.installationRequest = { _ in
      modelCalls += 1
      if stage == .model {
        let success = await oldWait.wait()
        if !success { throw CancellationError() }
      }
      if stage == .modelDownload {
        return {
          let success = await oldWait.wait()
          if !success { throw CancellationError() }
        }
      }
      return nil
    }
    dependencies.audioInput = { _ in
      inputCalls += 1
      let created = MicrophoneCaptureSpy(format: format)
      microphone = created
      return .init(microphone: created, notice: .microphoneFallback)
    }
    dependencies.bestFormat = { _, _ in
      formatCalls += 1
      if stage == .format { return await oldWait.wait() ? format : nil }
      return format
    }
    let engine = SpeechAnalyzerEngine(
      locale: Locale(identifier: "ja-JP"), deviceUID: nil,
      verificationCache: SpeechModelVerificationCache(), audioInputExclusiveAccess: access,
      dependencies: dependencies
    )
    if stage == .captureStart { delegate.onCaptureWillStart = { _ = await oldWait.wait() } }
    engine.delegate = delegate
    engine.start()
    let oldTask = try #require(engine.startTask)
    await oldWait.waitForArrival()
    if stop { await engine.stop() } else { engine.cancel() }
    #expect(engine.state == .idle)
    #expect(delegate.statuses.last == .some(nil))
    #expect(acquires == 0)
    #expect(microphone?.isRunning != true)

    engine.start()
    let nextTask = try #require(engine.startTask)
    await nextWait.waitForArrival()
    let statusesBeforeOldReturn = delegate.statuses
    let noticesBeforeOldReturn = delegate.notices
    oldWait.resume(returning: !fail)
    await oldTask.value
    #expect(engine.state == .listening)
    #expect(delegate.statuses == statusesBeforeOldReturn)
    #expect(delegate.notices == noticesBeforeOldReturn)
    #expect(delegate.errors.isEmpty)
    #expect(acquires == 0)
    #expect(microphone?.isRunning != true)
    #expect(modelCalls == (stage == .permission ? 0 : 1))
    #expect(inputCalls == (stage == .format ? 1 : 0))
    #expect(formatCalls == (stage == .format ? 1 : 0))
    #expect(microphone == nil)

    engine.cancel()
    nextWait.resume(returning: false)
    await nextTask.value
    #expect(engine.state == .idle)
    #expect(delegate.errors.isEmpty)
    #expect(acquires == 0)
    access.clearActive(monitorID)
  }

  @Test func activePreparationStillReportsFormatFailure() async throws {
    let arrived = SpeechPreparationSuspension<Bool>()
    var dependencies = SpeechAnalyzerEngine.Dependencies()
    dependencies.permissionAction = { .proceed }
    dependencies.installationRequest = { _ in nil }
    dependencies.audioInput = { _ in
      .init(
        microphone: MicrophoneCaptureSpy(
          format: AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!),
        notice: nil)
    }
    dependencies.bestFormat = { _, _ in
      _ = await arrived.wait()
      return nil
    }
    let delegate = SpeechResultRecorder()
    let engine = SpeechAnalyzerEngine(
      locale: Locale(identifier: "ja-JP"), deviceUID: nil,
      verificationCache: SpeechModelVerificationCache(),
      audioInputExclusiveAccess: AudioInputExclusiveAccess(), dependencies: dependencies
    )
    engine.delegate = delegate
    engine.start()
    let task = try #require(engine.startTask)
    await arrived.waitForArrival()
    arrived.resume(returning: true)
    await task.value
    #expect(delegate.errors == [.noCompatibleAudioFormat])
    #expect(engine.state != .listening)
    engine.cancel()
  }
}

extension SpeechAnalyzerEngineTests {
  @Test(arguments: [VoiceInputEngineError.noAudioInputDevice,
    .audioFormatConversionNotSupported,
    .audioEngineStartFailed(description: "Client format was rejected"),
  ])
  func audioConfigurationFailureEndsPreparation(error: VoiceInputEngineError) async throws {
    var dependencies = SpeechAnalyzerEngine.Dependencies()
    dependencies.permissionAction = { .proceed }
    dependencies.installationRequest = { _ in nil }
    dependencies.audioInput = { _ in throw error }
    dependencies.bestFormat = { _, _ in
      Issue.record("A failed capture configuration must not reach analyzer preparation")
      return nil
    }
    let access = AudioInputExclusiveAccess()
    var acquisitions = 0
    var monitorOwner = AsyncOperationOwner()
    let monitor = monitorOwner.begin()
    access.markAsActive(id: monitor) { acquisitions += 1 }
    let delegate = SpeechResultRecorder()
    let engine = SpeechAnalyzerEngine(
      locale: Locale(identifier: "ja-JP"), deviceUID: nil,
      verificationCache: SpeechModelVerificationCache(), audioInputExclusiveAccess: access,
      dependencies: dependencies)
    engine.delegate = delegate
    engine.start()
    let task = try #require(engine.startTask)
    await task.value
    #expect(delegate.errors == [error])
    #expect(engine.state != .listening)
    #expect(acquisitions == 0)
    #expect(await engine.restartTranscriber() == false)
    #expect(delegate.errors == [error, error])
    engine.cancel()
    access.clearActive(monitor)
  }
}

private enum RestartCaptureFailure: CaseIterable, Sendable {
  case none, configuration, changedFormat
}

private enum RestartInterruption: CaseIterable, Sendable {
  case none, abandonRestart, cancelAndStart, stopAndStart
}

extension SpeechAnalyzerEngineTests {
  @Test(arguments: RestartInterruption.allCases)
  fileprivate func restartStopsWaitingForAnUnresponsiveAnalyzer(
    interruption: RestartInterruption
  ) async throws {
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1))
    let oldCancellation = SpeechPreparationSuspension<Bool>()
    let (oldCancellationCompletion, markOldCancellationComplete) = AsyncStream<Void>.makeStream()
    weak var microphone: MicrophoneCaptureSpy?
    var dependencies = SpeechAnalyzerEngine.Dependencies()
    dependencies.permissionAction = { .proceed }
    dependencies.installationRequest = { _ in nil }
    dependencies.audioInput = { _ in
      let created = MicrophoneCaptureSpy(format: format)
      microphone = created
      return .init(microphone: created, notice: nil)
    }
    dependencies.bestFormat = { _, _ in format }
    dependencies.cancelForRestart = { _ in
      _ = await oldCancellation.wait()
      markOldCancellationComplete.finish()
    }
    let access = AudioInputExclusiveAccess()
    let delegate = SpeechResultRecorder()
    let engine = SpeechAnalyzerEngine(
      locale: Locale(identifier: "ja-JP"), deviceUID: nil,
      verificationCache: SpeechModelVerificationCache(), audioInputExclusiveAccess: access,
      dependencies: dependencies)
    engine.delegate = delegate
    defer { engine.cancel() }
    engine.start()
    await (try #require(engine.startTask)).value
    try #require(engine.hasActiveRecognitionSession)
    let oldSession = engine.recognitionSessionID

    var captureStopNotices = 0
    delegate.onCaptureWillStop = { captureStopNotices += 1 }
    var restarted: Bool?
    let restart = Task { restarted = await engine.restartTranscriber() }
    await oldCancellation.waitForArrival()
    defer { oldCancellation.resume(returning: true) }
    #expect(microphone?.isRunning == false)

    let startNewOwner = interruption == .cancelAndStart || interruption == .stopAndStart
    if interruption == .abandonRestart { restart.cancel() }
    if startNewOwner {
      if interruption == .cancelAndStart { engine.cancel() } else { await engine.stop() }
      #expect(engine.state == .idle)
      engine.start()
      await (try #require(engine.startTask)).value
    }

    if case .timedOut = await TaskTimeout.wait(restart, seconds: 3) {
      Issue.record("Restart still awaits the old analyzer")
      oldCancellation.resume(returning: true)
      await restart.value
      return
    }
    #expect(restarted == false)
    if !startNewOwner {
      #expect(!engine.hasActiveRecognitionSession)
      #expect(captureStopNotices == 1)
      #expect(microphone == nil)
      #expect(!access.isInUse)
      #expect(delegate.activatedRestarts.isEmpty)
      #expect(delegate.errors == [.recognitionRestartTimedOut])
      #expect(engine.state == .restartPreparationFailed(.recognitionRestartTimedOut))
      #expect(await engine.restartTranscriber())
      #expect(delegate.activatedRestarts == [engine.recognitionSessionID])
    } else {
      #expect(delegate.errors.isEmpty)
      #expect(delegate.activatedRestarts.isEmpty)
    }
    let newSession = engine.recognitionSessionID
    let errorsBeforeOldCompletion = delegate.errors
    oldCancellation.resume(returning: true)
    var oldCompletion = oldCancellationCompletion.makeAsyncIterator()
    _ = await oldCompletion.next()
    #expect(engine.recognitionSessionID != oldSession)
    #expect(engine.recognitionSessionID == newSession)
    #expect(delegate.errors == errorsBeforeOldCompletion)
    #expect(engine.state == .listening)
    #expect(engine.hasActiveRecognitionSession)
    #expect(microphone?.isRunning == true)
    #expect(access.isInUse)
  }

  @Test(arguments: RestartCaptureFailure.allCases)
  fileprivate func restartReconfiguresCaptureAndReleasesAccess(
    failureStage: RestartCaptureFailure
  ) async throws {
    let fail = failureStage == .configuration
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1))
    let changedFormat = try #require(
      AVAudioFormat(standardFormatWithSampleRate: 24000, channels: 1))
    let failure = VoiceInputEngineError.audioFormatConversionNotSupported
    var configurations = 0
    weak var microphone: MicrophoneCaptureSpy?
    var dependencies = SpeechAnalyzerEngine.Dependencies()
    dependencies.permissionAction = { .proceed }
    dependencies.installationRequest = { _ in nil }
    dependencies.audioInput = { _ in
      configurations += 1
      if configurations > 1 {
        if failureStage == .configuration, configurations <= 3 { throw failure }
      }
      let created = MicrophoneCaptureSpy(
        format: failureStage == .changedFormat && configurations > 1 ? changedFormat : format)
      microphone = created
      return .init(microphone: created, notice: nil)
    }
    dependencies.bestFormat = { _, capture in
      #expect(capture == format)
      return format
    }
    let access = AudioInputExclusiveAccess()
    let delegate = SpeechResultRecorder()
    let engine = SpeechAnalyzerEngine(
      locale: Locale(identifier: "ja-JP"), deviceUID: nil,
      verificationCache: SpeechModelVerificationCache(), audioInputExclusiveAccess: access,
      dependencies: dependencies)
    engine.delegate = delegate
    engine.start()
    let task = try #require(engine.startTask)
    await task.value
    #expect(delegate.errors.isEmpty)
    #expect(microphone?.isRunning == true)
    #expect(access.isInUse)
    #expect(await engine.restartTranscriber() == !fail)
    #expect(configurations == 2)
    switch failureStage {
    case .none, .changedFormat:
      #expect(delegate.errors.isEmpty)
    case .configuration:
      #expect(delegate.errors == [failure])
    }
    if fail {
      #expect(engine.state != .listening)
      #expect(microphone == nil)
      #expect(!access.isInUse)
      #expect(await engine.restartTranscriber() == false)
      #expect(delegate.errors == [failure, failure])
      #expect(configurations == 3)
      #expect(delegate.activatedRestarts.isEmpty)
      #expect(!access.isInUse)
      let previousSession = engine.recognitionSessionID
      #expect(await engine.restartTranscriber())
      #expect(engine.recognitionSessionID != previousSession)
      #expect(configurations == 4)
      #expect(delegate.errors == [failure, failure])
    }
    #expect(engine.state == .listening)
    #expect(delegate.activatedRestarts == [engine.recognitionSessionID])
    #expect(microphone?.isRunning == true)
    #expect(
      microphone?.format
        == (failureStage == .changedFormat ? changedFormat : format))
    #expect(access.isInUse)
    #expect(delegate.captureStarts == 2)
    var wasRunningBeforeStop: [Bool] = []
    delegate.onCaptureWillStop = { wasRunningBeforeStop.append(microphone?.isRunning == true) }
    await engine.stop()
    #expect(wasRunningBeforeStop.first == true)
    #expect(engine.state == .idle)
    #expect(microphone == nil)
    #expect(!access.isInUse)
    engine.cancel()
  }
}

extension SpeechAnalyzerEngineTests {
  @Test func conversionFailureNoticeBelongsToAcceptedStartAcrossRestart() async throws {
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1))
    var dependencies = SpeechAnalyzerEngine.Dependencies()
    dependencies.permissionAction = { .proceed }
    dependencies.installationRequest = { _ in nil }
    dependencies.audioInput = { _ in
      return .init(microphone: MicrophoneCaptureSpy(format: format), notice: nil)
    }
    dependencies.bestFormat = { _, _ in format }
    let delegate = SpeechResultRecorder()
    let engine = SpeechAnalyzerEngine(
      locale: Locale(identifier: "ja-JP"), deviceUID: nil,
      verificationCache: SpeechModelVerificationCache(),
      audioInputExclusiveAccess: AudioInputExclusiveAccess(), dependencies: dependencies)
    engine.delegate = delegate
    let idleFailure = engine.makeAudioConversionFailureHandler()
    engine.start()
    await engine.startTask?.value
    let oldFailure = engine.makeAudioConversionFailureHandler()
    await idleFailure()
    #expect(!delegate.notices.contains(.audioConversionFailure))
    await oldFailure()
    engine.start()
    await oldFailure()
    #expect(delegate.notices.filter { $0 == .audioConversionFailure }.count == 1)
    #expect(await engine.restartTranscriber())
    await engine.makeAudioConversionFailureHandler()()
    #expect(delegate.notices.filter { $0 == .audioConversionFailure }.count == 1)
    #expect(engine.state == .listening)
    #expect(delegate.errors.isEmpty)
    await engine.stop()
    await oldFailure()
    #expect(delegate.notices.filter { $0 == .audioConversionFailure }.count == 1)
    engine.start()
    await engine.startTask?.value
    await oldFailure()
    #expect(delegate.notices.filter { $0 == .audioConversionFailure }.count == 1)
    let newFailure = engine.makeAudioConversionFailureHandler()
    await newFailure()
    #expect(delegate.notices.filter { $0 == .audioConversionFailure }.count == 2)
    engine.cancel()
    await newFailure()
    #expect(delegate.notices.filter { $0 == .audioConversionFailure }.count == 2)
  }

  @Test func conversionDeliveryContinuesAfterFailureAndIgnoresNoOutput() async throws {
    let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
    let (failures, failureContinuation) = AsyncStream<Void>.makeStream()
    let reportFailure: @Sendable () async -> Void = { failureContinuation.yield(()) }
    SpeechAnalyzerEngine.deliverAudioConversion(.noOutput, to: continuation, reportFailure: reportFailure)
    SpeechAnalyzerEngine.deliverAudioConversion(.failure, to: continuation, reportFailure: reportFailure)
    var failureIterator = failures.makeAsyncIterator()
    _ = await failureIterator.next()
    failureContinuation.finish()
    #expect(await failureIterator.next() == nil)
    let format = try #require(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: false))
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 32))
    buffer.frameLength = 32
    SpeechAnalyzerEngine.deliverAudioConversion(.audio(buffer), to: continuation, reportFailure: reportFailure)
    continuation.finish()
    var inputs = stream.makeAsyncIterator()
    #expect(await inputs.next() != nil)
    #expect(await inputs.next() == nil)
  }
}

extension SpeechAnalyzerEngineTests {
  enum ResultTermination: CaseIterable {
    case endOfResults
    case cancellation
    case failure
  }

  @Test(arguments: ResultTermination.allCases)
  func unexpectedResultTerminationReleasesCaptureAndCanRestart(
    termination: ResultTermination
  ) async throws {
    let (endFirstStream, firstStream) = AsyncStream<Void>.makeStream()
    let (endSecondStream, secondStream) = AsyncStream<Void>.makeStream()
    let (reportedErrors, reportError) = AsyncStream<VoiceInputEngineError>.makeStream()
    let streamError = NSError(domain: "Speech", code: 1)
    var sessions = 0
    var dependencies = try offlineDependencies()
    dependencies.consumeResults = { _, _ in
      sessions += 1
      if sessions == 1 {
        for await _ in endFirstStream {}
        switch termination {
        case .endOfResults: break
        case .cancellation: throw CancellationError()
        case .failure: throw streamError
        }
      } else {
        for await _ in endSecondStream {}
        throw CancellationError()
      }
    }
    dependencies.finalize = { _ in secondStream.finish() }
    let access = AudioInputExclusiveAccess()
    let engine = makeOfflineEngine(dependencies, audioInputExclusiveAccess: access)
    let delegate = SpeechResultRecorder()
    delegate.onError = { reportError.yield($0) }
    engine.delegate = delegate
    defer {
      engine.cancel()
      firstStream.finish()
      secondStream.finish()
      reportError.finish()
    }

    engine.start()
    await (try #require(engine.startTask)).value
    try #require(engine.hasActiveRecognitionSession)
    #expect(access.isInUse)
    let firstSession = engine.recognitionSessionID
    firstStream.finish()
    var errors = reportedErrors.makeAsyncIterator()
    let expectedError: VoiceInputEngineError =
      switch termination {
      case .endOfResults, .cancellation: .recognitionEnded
      case .failure: .recognitionError(description: streamError.localizedDescription)
      }
    #expect(await errors.next() == expectedError)
    #expect(engine.state == .error(expectedError))
    #expect(!engine.hasActiveRecognitionSession)
    #expect(!access.isInUse)

    try #require(await engine.restartTranscriber())
    #expect(engine.hasActiveRecognitionSession)
    #expect(access.isInUse)
    #expect(engine.recognitionSessionID != firstSession)
    #expect(delegate.activatedRestarts == [engine.recognitionSessionID])
    await engine.stop()
    #expect(engine.state == .idle)
    #expect(!engine.hasActiveRecognitionSession)
    #expect(!access.isInUse)
    #expect(delegate.errors == [expectedError])
  }

  @Test func oldResultDeliveryIsRejectedAfterRestartWithinTheSameStart() async throws {
    typealias Delivery = @MainActor @Sendable (SpeechAnalyzerEngine.RecognitionResult) -> Bool
    let (deliveries, publishDelivery) = AsyncStream<Delivery>.makeStream()
    var dependencies = try offlineDependencies()
    dependencies.consumeResults = { _, deliver in
      publishDelivery.yield(deliver)
      let (results, _) = AsyncStream<Void>.makeStream()
      for await _ in results {}
    }
    dependencies.cancelForRestart = { _ in }
    let engine = makeOfflineEngine(dependencies)
    let delegate = SpeechResultRecorder()
    engine.delegate = delegate
    defer { engine.cancel() }

    engine.start()
    await (try #require(engine.startTask)).value
    var iterator = deliveries.makeAsyncIterator()
    let old = try #require(await iterator.next())
    let oldSession = engine.recognitionSessionID
    try #require(await engine.restartTranscriber())
    let current = try #require(await iterator.next())
    #expect(engine.recognitionSessionID != oldSession)

    let range = CMTimeRange(start: .zero, duration: .init(value: 1, timescale: 1))
    #expect(!old(.init(text: "old", range: range, isFinal: false)))
    #expect(!old(.init(text: "old", range: range, isFinal: true)))
    #expect(current(.init(text: "current preview", range: range, isFinal: false)))
    #expect(current(.init(text: "current final", range: range, isFinal: true)))
    #expect(delegate.volatileTexts == ["current preview"])
    #expect(delegate.finalTexts == ["current final"])
  }

  @Test func delayedStopCannotTearDownAReplacementStart() async throws {
    let oldFinalize = SpeechPreparationSuspension<Bool>()
    var dependencies = try offlineDependencies()
    dependencies.finalize = { _ in _ = await oldFinalize.wait() }
    dependencies.consumeResults = { _, _ in
      let (results, _) = AsyncStream<Void>.makeStream()
      for await _ in results {}
    }
    let engine = makeOfflineEngine(dependencies)
    let delegate = SpeechResultRecorder()
    engine.delegate = delegate
    defer { engine.cancel() }

    engine.start()
    await (try #require(engine.startTask)).value
    try #require(engine.hasActiveRecognitionSession)
    let oldStop = Task { await engine.stop() }
    await oldFinalize.waitForArrival()
    defer { oldFinalize.resume(returning: true) }
    engine.cancel()
    engine.start()
    await (try #require(engine.startTask)).value
    let currentSession = engine.recognitionSessionID
    let statuses = delegate.statuses
    oldFinalize.resume(returning: true)
    await oldStop.value
    #expect(engine.recognitionSessionID == currentSession)
    #expect(engine.state == .listening)
    #expect(engine.hasActiveRecognitionSession)
    #expect(delegate.statuses == statuses)
    await engine.makeAudioConversionFailureHandler()()
    #expect(delegate.notices.last == .audioConversionFailure)
  }

  private func offlineDependencies() throws -> SpeechAnalyzerEngine.Dependencies {
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1))
    var dependencies = SpeechAnalyzerEngine.Dependencies()
    dependencies.permissionAction = { .proceed }
    dependencies.installationRequest = { _ in nil }
    dependencies.bestFormat = { _, _ in format }
    dependencies.audioInput = { _ in
      return .init(microphone: MicrophoneCaptureSpy(format: format), notice: nil)
    }
    return dependencies
  }

  private func makeOfflineEngine(
    _ dependencies: SpeechAnalyzerEngine.Dependencies,
    audioInputExclusiveAccess: AudioInputExclusiveAccess = AudioInputExclusiveAccess()
  ) -> SpeechAnalyzerEngine {
    SpeechAnalyzerEngine(
      locale: Locale(identifier: "ja-JP"), deviceUID: nil,
      verificationCache: SpeechModelVerificationCache(),
      audioInputExclusiveAccess: audioInputExclusiveAccess, dependencies: dependencies)
  }
}

@MainActor
private final class MicrophoneCaptureSpy: SpeechMicrophoneCapturing {
  let format: AVAudioFormat
  private(set) var isRunning = false
  private(set) var starts = 0
  private(set) var deliver: (@Sendable (AVAudioPCMBuffer) -> Void)?
  var startError: (any Error)?

  init(format: AVAudioFormat) {
    self.format = format
  }

  func start(deliver: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws {
    if let startError { throw startError }
    self.deliver = deliver
    starts += 1
    isRunning = true
  }

  func stop() {
    isRunning = false
  }

  private(set) var wasRunningWhenHeadsetReturned: [Bool] = []
  func returnHeadsetToPlayback() { wasRunningWhenHeadsetReturned.append(isRunning) }
}

extension SpeechAnalyzerEngineTests {
  @Test(arguments: [false, true])
  func eachRecognitionRecordsFromItsOwnMicrophone(cancel: Bool) async throws {
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1))
    let analyzerFormat = try #require(
      AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1))
    var captures: [MicrophoneCaptureSpy] = []
    var dependencies = SpeechAnalyzerEngine.Dependencies()
    dependencies.permissionAction = { .proceed }
    dependencies.installationRequest = { _ in nil }
    dependencies.audioInput = { _ in
      let capture = MicrophoneCaptureSpy(format: format)
      captures.append(capture)
      return .init(microphone: capture, notice: nil)
    }
    dependencies.bestFormat = { _, _ in analyzerFormat }
    let access = AudioInputExclusiveAccess()
    let delegate = SpeechResultRecorder()
    let engine = SpeechAnalyzerEngine(
      locale: Locale(identifier: "ja-JP"), deviceUID: "built-in",
      verificationCache: SpeechModelVerificationCache(), audioInputExclusiveAccess: access,
      dependencies: dependencies)
    engine.delegate = delegate
    engine.start()
    await (try #require(engine.startTask)).value
    #expect(captures.map(\.isRunning) == [true])
    #expect(delegate.captureStarts == 1)

    #expect(await engine.restartTranscriber())
    #expect(captures.map(\.isRunning) == [false, true])
    #expect(delegate.captureStarts == 2)

    var wasRunningBeforeStop: [Bool] = []
    delegate.onCaptureWillStop = { wasRunningBeforeStop.append(captures[1].isRunning) }
    if cancel { engine.cancel() } else { await engine.stop() }
    #expect(wasRunningBeforeStop.first == true)
    #expect(captures.map(\.isRunning) == [false, false])
    #expect(captures.map(\.starts) == [1, 1])
    #expect(captures.map(\.wasRunningWhenHeadsetReturned) == [[], [false]])
    #expect(delegate.errors.isEmpty)
    #expect(!access.isInUse)
  }

  @Test(.timeLimit(.minutes(1)))
  func firstSoundIsReportedOnceAndVoiceWhenSpeechFollows() async throws {
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1))
    let analyzerFormat = try #require(
      AVAudioFormat(
        commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true))
    let capture = MicrophoneCaptureSpy(format: format)
    var dependencies = SpeechAnalyzerEngine.Dependencies()
    dependencies.permissionAction = { .proceed }
    dependencies.installationRequest = { _ in nil }
    dependencies.audioInput = { _ in .init(microphone: capture, notice: nil) }
    dependencies.bestFormat = { _, _ in analyzerFormat }
    let delegate = SpeechResultRecorder()
    let engine = SpeechAnalyzerEngine(
      locale: Locale(identifier: "ja-JP"), deviceUID: "built-in",
      verificationCache: SpeechModelVerificationCache(),
      audioInputExclusiveAccess: AudioInputExclusiveAccess(), dependencies: dependencies)
    engine.delegate = delegate
    defer { engine.cancel() }
    engine.start()
    await (try #require(engine.startTask)).value
    let deliver = try #require(capture.deliver)
    func send(_ sample: Float) throws {
      let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 160))
      buffer.frameLength = 160
      let samples = try #require(buffer.floatChannelData?[0])
      samples.update(repeating: 0, count: 160)
      samples[159] = sample
      deliver(buffer)
    }

    try send(0)
    for _ in 0..<20 { await Task.yield() }
    #expect(delegate.firstSoundCount == 0)

    try send(0.001)
    var firstSounds = delegate.firstSounds.stream.makeAsyncIterator()
    await firstSounds.next()
    try send(0.001)
    for _ in 0..<20 { await Task.yield() }
    #expect(delegate.firstSoundCount == 1)

    let speech = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8000))
    speech.frameLength = 8000
    try #require(speech.floatChannelData?[0]).update(repeating: 0.1, count: 8000)
    deliver(speech)
    var heardVoices = delegate.heardVoices.stream.makeAsyncIterator()
    await heardVoices.next()
    #expect(delegate.firstSoundCount == 1)
  }

  @Test func microphoneStartFailureIsReported() async throws {
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1))
    let capture = MicrophoneCaptureSpy(format: format)
    let failure = VoiceInputEngineError.noAudioInputDevice
    capture.startError = failure
    var dependencies = SpeechAnalyzerEngine.Dependencies()
    dependencies.permissionAction = { .proceed }
    dependencies.installationRequest = { _ in nil }
    dependencies.audioInput = { _ in .init(microphone: capture, notice: nil) }
    dependencies.bestFormat = { _, _ in format }
    let access = AudioInputExclusiveAccess()
    let delegate = SpeechResultRecorder()
    let engine = SpeechAnalyzerEngine(
      locale: Locale(identifier: "ja-JP"), deviceUID: "built-in",
      verificationCache: SpeechModelVerificationCache(), audioInputExclusiveAccess: access,
      dependencies: dependencies)
    engine.delegate = delegate
    engine.start()
    await (try #require(engine.startTask)).value
    #expect(delegate.errors == [failure])
    #expect(delegate.captureStarts == 0)
    #expect(!access.isInUse)
  }
}
