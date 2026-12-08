import KoechoCore
import Testing

@testable import KoechoPlatform

@MainActor
struct SpeechModelPreparationTests {
  private let localeKey = "ja_jp"

  @Test func verifiedLocaleSkipsInstallationRequest() async throws {
    var installationRequestCalls = 0
    let cache = SpeechModelVerificationCache()

    cache.markVerified(localeKey: localeKey, after: cache.releaseRevision)
    try await SpeechModelPreparation.ensureModelAvailable(
      localeKey: localeKey,
      verificationCache: cache,
      installationRequest: {
        installationRequestCalls += 1
        return nil
      },
      updateStatus: { _ in }
    )

    #expect(installationRequestCalls == 0)
    #expect(cache.isVerified(localeKey: localeKey))
  }

  @Test func missingRequestMarksVerifiedWithoutStatusUpdate() async throws {
    var installationRequestCalls = 0
    let cache = SpeechModelVerificationCache()
    var statuses: [VoiceInputEngineStatus?] = []

    try await SpeechModelPreparation.ensureModelAvailable(
      localeKey: localeKey,
      verificationCache: cache,
      installationRequest: {
        installationRequestCalls += 1
        return nil
      },
      updateStatus: { statuses.append($0) }
    )

    #expect(installationRequestCalls == 1)
    #expect(cache.isVerified(localeKey: localeKey))
    #expect(statuses.isEmpty)
  }

  @Test func successfulDownloadUpdatesStatusAndMarksVerified() async throws {
    let cache = SpeechModelVerificationCache()
    var statuses: [VoiceInputEngineStatus?] = []
    var didDownload = false

    try await SpeechModelPreparation.ensureModelAvailable(
      localeKey: localeKey,
      verificationCache: cache,
      installationRequest: {
        {
          didDownload = true
        }
      },
      updateStatus: { statuses.append($0) }
    )

    #expect(didDownload)
    #expect(statuses == [.downloadingModel, nil])
    #expect(cache.isVerified(localeKey: localeKey))
  }

  @Test func installationRequestFailureClearsStatusAndDoesNotMarkVerified() async {
    let cache = SpeechModelVerificationCache()
    var statuses: [VoiceInputEngineStatus?] = []

    await #expect(throws: TestModelError.failure) {
      try await SpeechModelPreparation.ensureModelAvailable(
        localeKey: localeKey,
        verificationCache: cache,
        installationRequest: {
          throw TestModelError.failure
        },
        updateStatus: { statuses.append($0) }
      )
    }
    #expect(statuses == [nil])
    #expect(!cache.isVerified(localeKey: localeKey))
  }

  @Test func downloadFailureClearsStatusAndDoesNotMarkVerified() async {
    let cache = SpeechModelVerificationCache()
    var statuses: [VoiceInputEngineStatus?] = []

    await #expect(throws: TestModelError.failure) {
      try await SpeechModelPreparation.ensureModelAvailable(
        localeKey: localeKey,
        verificationCache: cache,
        installationRequest: {
          { throw TestModelError.failure }
        },
        updateStatus: { statuses.append($0) }
      )
    }
    #expect(statuses == [.downloadingModel, nil])
    #expect(!cache.isVerified(localeKey: localeKey))
  }
}

private enum TestModelError: Error {
  case failure
}

extension SpeechModelPreparationTests {
  @Test func cancelledCacheHitThrowsWithoutVerifyingOrReporting() async {
    let cache = SpeechModelVerificationCache()
    cache.markVerified(localeKey: localeKey, after: cache.releaseRevision)
    let wait = SpeechPreparationSuspension<Bool>()
    var calls = 0
    let task = Task { @MainActor in
      _ = await wait.wait()
      do {
        try await SpeechModelPreparation.ensureModelAvailable(
          localeKey: localeKey,
          verificationCache: cache,
          installationRequest: {
            calls += 1
            return nil
          },
          updateStatus: { _ in calls += 1 }
        )
        Issue.record("Cancelled cache hit returned success")
      } catch {
        #expect(error is CancellationError)
      }
    }
    await wait.waitForArrival()
    task.cancel()
    wait.resume(returning: true)
    await task.value
    #expect(calls == 0)
    #expect(cache.isVerified(localeKey: localeKey))
  }

  @Test(arguments: [false, true], [false, true])
  func cancelledRequestOrDownloadCannotVerifyOrReportFailure(download: Bool, fail: Bool) async {
    let wait = SpeechPreparationSuspension<Bool>()
    let cache = SpeechModelVerificationCache()
    var downloads = 0
    var statuses: [VoiceInputEngineStatus?] = []
    let task = Task { @MainActor in
      do {
        try await SpeechModelPreparation.ensureModelAvailable(
          localeKey: localeKey,
          verificationCache: cache,
          installationRequest: {
            if !download {
              _ = await wait.wait()
              if fail { throw TestModelError.failure }
            }
            return {
              downloads += 1
              if download {
                _ = await wait.wait()
                if fail { throw TestModelError.failure }
              }
            }
          },
          updateStatus: { statuses.append($0) }
        )
        Issue.record("Cancelled model preparation returned success")
      } catch {
        #expect(error is CancellationError)
      }
    }
    await wait.waitForArrival()
    task.cancel()
    wait.resume(returning: true)
    await task.value
    #expect(!cache.isVerified(localeKey: localeKey))
    #expect(downloads == (download ? 1 : 0))
    #expect(statuses == (download ? [.downloadingModel] : []))
  }
}
