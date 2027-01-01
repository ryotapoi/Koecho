import Foundation
import KoechoCore
import Testing

@testable import KoechoPlatform

@MainActor
@Suite
struct SpeechAnalyzerLocaleManagerTests {
  @Test func initialState() {
    let manager = SpeechAnalyzerLocaleManager()
    #expect(manager.allLocales.isEmpty)
    #expect(manager.isLoading == true)
    #expect(manager.isDownloading == false)
    #expect(manager.downloadErrorDetail == nil)
    #expect(manager.reservedLocales.isEmpty)
  }

  @Test(arguments: [false, true])
  func selectionReflectsReservationForEquivalentIdentifier(cached: Bool) async {
    let models = LocaleModels()
    let manager = models.manager()
    _ = await manager.loadLocales(currentSelection: "ja_JP")
    #expect(!manager.reservedLocales.contains { $0.identifier == "fr_FR" })

    if cached {
      models.reserved.append(Locale(identifier: "fr-FR"))
      models.cache.markVerified(
        localeKey: SpeechLocale.normalizationKey("fr-FR"), after: models.cache.releaseRevision)
    } else {
      models.installationRequest = { [unowned models, weak manager] _ in
        #expect(manager?.isDownloading == true)
        return { models.reserved.append(Locale(identifier: "fr-FR")) }
      }
    }

    await manager.downloadAsset(for: "fr-FR", currentSelection: "fr-FR")

    #expect(manager.reservedLocales.contains { $0.identifier == "fr_FR" })
    #expect(manager.allLocales.first { $0.identifier == "fr_FR" }?.isReserved == true)
    #expect(models.installationRequests.count == (cached ? 0 : 1))
    #expect(!manager.isDownloading)
  }

  @Test func installedHaasIsSelectableAndDeletingItFallsBackToAppleJapanese() async throws {
    let directory = URL.temporaryDirectory.appending(path: "HaasSelectionTests-\(UUID())")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try Data().write(to: directory.appending(path: "ready"))
    let installation = HaasModelInstallation(
      directory: directory,
      download: HaasModelDownload(
        source: URL(string: "https://haas-test.invalid/")!, files: [], compilationSpace: 0))
    let models = LocaleModels()
    let manager = models.manager(haas: installation)
    let japanese = SpeechLocale.haasJapanese

    #expect(await manager.loadLocales(currentSelection: japanese) == nil)
    #expect(Set(manager.allLocales.map(\.identifier)) == ["fr_FR", "ja_JP"])
    #expect(Set(manager.reservedLocales.map(\.identifier)) == ["ja_JP", japanese])
    #expect(manager.nextSelection(currentSelection: "ja-JP", items: manager.reservedLocales) == japanese)
    #expect(models.installationRequests.isEmpty)

    try await installation.remove()

    #expect(await manager.refreshReservedList(currentSelection: japanese) == "ja_JP")
    #expect(manager.reservedLocales.map(\.identifier) == ["ja_JP"])
  }

  @Test func verificationWithoutReservationDoesNotAddLocaleToPicker() async {
    let models = LocaleModels()
    let manager = models.manager()
    _ = await manager.loadLocales(currentSelection: "ja_JP")

    await manager.downloadAsset(for: "fr_FR", currentSelection: "fr_FR")
    await manager.downloadAsset(for: "fr-FR", currentSelection: "fr_FR")

    #expect(models.cache.isVerified(localeKey: SpeechLocale.normalizationKey("fr_FR")))
    #expect(models.installationRequests.count == 1)
    #expect(manager.reservedLocales.map(\.identifier) == ["ja_JP"])
    #expect(manager.allLocales.first { $0.identifier == "fr_FR" }?.isReserved == false)
  }

  @Test func explicitDownloadChecksModelDespiteCacheAndReflectsReservation() async throws {
    let models = LocaleModels()
    let manager = models.manager()
    _ = await manager.loadLocales(currentSelection: "ja_JP")
    let french = try #require(manager.allLocales.first { $0.identifier == "fr_FR" })
    models.cache.markVerified(localeKey: french.normalizedKey, after: models.cache.releaseRevision)
    models.installationRequest = { [unowned models, weak manager] _ in
      #expect(manager?.isDownloading == false)
      return { models.reserved.append(Locale(identifier: "fr-FR")) }
    }

    try await manager.downloadLocale(french)

    #expect(models.installationRequests.count == 1)
    #expect(manager.reservedLocales.contains { $0.identifier == french.identifier })
    #expect(manager.allLocales.first { $0.identifier == french.identifier }?.isReserved == true)
  }

  @Test func refusedReleaseKeepsLanguageReservedDuringAndAfterTheRequest() async throws {
    let models = LocaleModels()
    let manager = models.manager()
    _ = await manager.loadLocales(currentSelection: "ja_JP")
    let japanese = try #require(manager.reservedLocales.first)
    let release = SpeechPreparationSuspension<Bool>()
    models.release = { _ in await release.wait() }

    let task = Task { await manager.releaseLocale(japanese) }
    await release.waitForArrival()
    #expect(manager.allLocales.first { $0.id == japanese.id }?.isReserved == true)
    #expect(manager.reservedLocales == [japanese])
    release.resume(returning: false)
    #expect(await task.value == .stillReserved)

    #expect(manager.allLocales.first { $0.id == japanese.id }?.isReserved == true)
    #expect(manager.reservedLocales == [japanese])
    #expect(models.cache.isVerified(localeKey: japanese.normalizedKey))
  }

  @Test func oldModelDownloadCannotVerifyTheReleasedLanguage() async throws {
    let models = LocaleModels()
    let manager = models.manager()
    _ = await manager.loadLocales(currentSelection: "ja_JP")
    let japanese = try #require(manager.reservedLocales.first)
    let pendingDownload = SpeechPreparationSuspension<Bool>()
    let otherDownload = SpeechPreparationSuspension<Bool>()
    models.installationRequest = { locale in
      let download = locale.identifier == "ja_JP" ? pendingDownload : otherDownload
      return { _ = await download.wait() }
    }
    let task = Task { try await models.manager().downloadLocale(japanese) }
    await pendingDownload.waitForArrival()
    let other = Task { await manager.downloadAsset(for: "fr-FR", currentSelection: "fr_FR") }
    await otherDownload.waitForArrival()

    let equivalent = LocaleItem(
      identifier: "ja-JP", displayName: japanese.displayName,
      normalizedKey: japanese.normalizedKey, isReserved: true)
    #expect(await manager.releaseLocale(equivalent) == .released)
    pendingDownload.resume(returning: true)
    otherDownload.resume(returning: true)
    try await task.value
    await other.value

    #expect(!models.cache.isVerified(localeKey: japanese.normalizedKey))
    #expect(models.cache.isVerified(localeKey: SpeechLocale.normalizationKey("fr_FR")))
    #expect(manager.reservedLocales.isEmpty)

    models.installationRequest = { [unowned models] locale in
      { models.reserved.append(locale) }
    }
    await manager.downloadAsset(for: "ja-JP", currentSelection: "ja_JP")
    #expect(models.installationRequests.map(\.identifier) == ["ja_JP", "fr-FR", "ja-JP"])
    #expect(models.cache.isVerified(localeKey: japanese.normalizedKey))
    #expect(manager.reservedLocales == [japanese])
  }

  @Test(arguments: [false, true])
  func cancelledSettingsLoadLeavesCurrentReservationsAvailable(settingsFinishesFirst: Bool) async {
    let models = LocaleModels()
    let manager = models.manager()
    let startupRead = SpeechPreparationSuspension<[Locale]>()
    let settingsRead = SpeechPreparationSuspension<[Locale]>()
    let startupReservations = models.reserved
    let settingsReservations = startupReservations + [Locale(identifier: "fr_FR")]

    models.reservationRead = { await startupRead.wait() }
    let startup = Task { await manager.refreshReservations() }
    await startupRead.waitForArrival()

    models.reservationRead = { await settingsRead.wait() }
    let settings = Task { await manager.loadLocales(currentSelection: "en-US") }
    await settingsRead.waitForArrival()
    settings.cancel()

    if settingsFinishesFirst {
      settingsRead.resume(returning: settingsReservations)
      #expect(await settings.value == nil)
      startupRead.resume(returning: startupReservations)
      #expect(await startup.value)
    } else {
      startupRead.resume(returning: startupReservations)
      #expect(await startup.value)
      settingsRead.resume(returning: settingsReservations)
      #expect(await settings.value == nil)
    }

    #expect(manager.reservedLocales.map(\.identifier) == startupReservations.map(\.identifier))
    #expect(models.installationRequests.isEmpty)
  }

  @Test(arguments: [false, true])
  func oldReservationReadCannotRestoreTheReleasedLanguage(anotherLanguageIsReserved: Bool)
    async throws
  {
    let models = LocaleModels()
    let manager = models.manager()
    if anotherLanguageIsReserved { models.reserved.append(Locale(identifier: "fr-FR")) }
    _ = await manager.loadLocales(currentSelection: "ja_JP")
    let japanese = try #require(manager.reservedLocales.first { $0.identifier == "ja_JP" })
    let snapshot = models.reserved
    let read = SpeechPreparationSuspension<[Locale]>()
    models.reservationRead = { await read.wait() }
    let refresh = Task { await manager.refreshReservedList(currentSelection: "ja_JP") }
    await read.waitForArrival()

    models.reservationRead = nil
    #expect(await manager.releaseLocale(japanese) == .released)
    read.resume(returning: snapshot)
    _ = await refresh.value

    #expect(
      manager.reservedLocales.map(\.identifier) == (anotherLanguageIsReserved ? ["fr_FR"] : []))
    #expect(models.installationRequests.isEmpty)
    #expect(!models.cache.isVerified(localeKey: japanese.normalizedKey))
  }

  @Test(arguments: [false, true])
  func alreadyAbsentLanguageIsClearedEvenWithoutAReleaseSuccess(disappearsDuringRelease: Bool)
    async throws
  {
    let models = LocaleModels()
    let manager = models.manager()
    _ = await manager.loadLocales(currentSelection: "ja_JP")
    let japanese = try #require(manager.reservedLocales.first)
    var releaseCalls = 0
    models.release = { [unowned models] _ in
      releaseCalls += 1
      models.reserved = []
      return false
    }
    if !disappearsDuringRelease { models.reserved = [] }

    #expect(await manager.releaseLocale(japanese) == .released)

    #expect(releaseCalls == (disappearsDuringRelease ? 1 : 0))
    #expect(manager.reservedLocales.isEmpty)
    #expect(!models.cache.isVerified(localeKey: japanese.normalizedKey))
  }

  @Test func oldReservationReadAfterPreparationCannotRestoreTheReleasedLanguage() async throws {
    let models = LocaleModels()
    let manager = models.manager()
    _ = await manager.loadLocales(currentSelection: "ja_JP")
    let french = try #require(manager.allLocales.first { $0.identifier == "fr_FR" })
    let read = SpeechPreparationSuspension<[Locale]>()
    models.reserved.append(Locale(identifier: "fr-FR"))
    let snapshot = models.reserved
    models.reservationRead = { await read.wait() }
    let task = Task { try await manager.downloadLocale(french) }
    await read.waitForArrival()

    models.reservationRead = nil
    #expect(await models.manager().releaseLocale(french) == .released)
    read.resume(returning: snapshot)
    try await task.value

    #expect(manager.reservedLocales.map(\.identifier) == ["ja_JP"])
    #expect(!models.cache.isVerified(localeKey: french.normalizedKey))
  }

  @Test(arguments: [false, true])
  func initialSelectionCorrectionRequiresTheLanguageToSurvivePreparation(releasesLanguage: Bool)
    async throws
  {
    let models = LocaleModels()
    let manager = models.manager()
    let japaneseKey = SpeechLocale.normalizationKey("ja-JP")
    models.cache.recordRelease(localeKey: japaneseKey)
    let download = SpeechPreparationSuspension<Bool>()
    models.installationRequest = { _ in
      { _ = await download.wait() }
    }

    let load = Task { await manager.loadLocales(currentSelection: "ja-JP") }
    await download.waitForArrival()
    let japanese = try #require(manager.reservedLocales.first)
    if releasesLanguage {
      #expect(await manager.releaseLocale(japanese) == .released)
    }
    download.resume(returning: true)

    #expect(await load.value == (releasesLanguage ? nil : "ja_JP"))
    #expect(manager.reservedLocales == (releasesLanguage ? [] : [japanese]))
    #expect(models.cache.isVerified(localeKey: japaneseKey) == !releasesLanguage)
    #expect(models.installationRequests.map(\.identifier) == ["ja_JP"])
  }

  @Test(arguments: [false, true], [false, true])
  func earlierPreparationDoesNotChangeCurrentDownloadDisplay(
    earlierFails: Bool, currentFails: Bool
  ) async {
    let models = LocaleModels()
    let manager = models.manager()
    models.cache.recordRelease(localeKey: SpeechLocale.normalizationKey("ja_JP"))
    let earlierModel = SpeechPreparationSuspension<String?>()
    let currentModel = SpeechPreparationSuspension<String?>()
    models.installationRequest = { locale in
      let model = locale.identifier == "fr_FR" ? earlierModel : currentModel
      return {
        if let detail = await model.wait() {
          throw NSError(
            domain: "ModelTest", code: 1, userInfo: [NSLocalizedDescriptionKey: detail])
        }
      }
    }

    let earlier = Task { await manager.loadLocales(currentSelection: "fr_FR") }
    await earlierModel.waitForArrival()
    #expect(!manager.isLoading)
    #expect(manager.reservedLocales.map(\.identifier) == ["ja_JP"])
    let current = Task { await manager.downloadAsset(for: "ja_JP", currentSelection: "ja_JP") }
    await currentModel.waitForArrival()

    earlierModel.resume(returning: earlierFails ? "Earlier model failed" : nil)
    _ = await earlier.value
    #expect(manager.isDownloading)
    #expect(manager.downloadErrorDetail == nil)
    #expect(
      models.cache.isVerified(localeKey: SpeechLocale.normalizationKey("fr_FR")) == !earlierFails)

    let currentError = currentFails ? "Current model failed" : nil
    currentModel.resume(returning: currentError)
    await current.value
    #expect(!manager.isDownloading)
    #expect(manager.downloadErrorDetail == currentError)
  }

  @Test func verifiedSelectionClearsEarlierProgressAndIgnoresLateFailure() async {
    let models = LocaleModels()
    let manager = models.manager()
    let earlierModel = SpeechPreparationSuspension<Bool>()
    models.installationRequest = { _ in
      return {
        _ = await earlierModel.wait()
        throw NSError(domain: "ModelTest", code: 1)
      }
    }

    let earlier = Task { await manager.loadLocales(currentSelection: "fr_FR") }
    await earlierModel.waitForArrival()
    #expect(manager.isDownloading)
    let reservationRead = SpeechPreparationSuspension<Bool>()
    models.beforeReservationRead = { _ = await reservationRead.wait() }
    let current = Task { await manager.downloadAsset(for: "ja_JP", currentSelection: "ja_JP") }
    await reservationRead.waitForArrival()
    #expect(!manager.isDownloading)
    #expect(manager.downloadErrorDetail == nil)
    reservationRead.resume(returning: true)
    await current.value

    earlierModel.resume(returning: true)
    _ = await earlier.value
    #expect(!manager.isDownloading)
    #expect(manager.downloadErrorDetail == nil)
  }

  @Test(arguments: [false, true])
  func settingsKeepPreparationFailureDetail(osCancellation: Bool) async throws {
    let models = LocaleModels()
    let manager = models.manager()
    _ = await manager.loadLocales(currentSelection: "ja_JP")
    let french = try #require(manager.allLocales.first { $0.identifier == "fr_FR" })
    let failure: any Error =
      osCancellation
      ? CancellationError()
      : NSError(
        domain: "ModelTest", code: 1,
        userInfo: [
          NSLocalizedDescriptionKey: "The model download failed at the source."
        ])
    models.installationRequest = { _ in { throw failure } }

    await manager.downloadAsset(for: french.identifier, currentSelection: french.identifier)
    #expect(manager.downloadErrorDetail == failure.localizedDescription)
    #expect(!manager.isDownloading)

    do {
      try await manager.downloadLocale(french)
      Issue.record("Explicit download returned success after preparation failed")
    } catch {
      #expect(error.localizedDescription == failure.localizedDescription)
      #expect((error is CancellationError) == osCancellation)
    }
    #expect(!models.cache.isVerified(localeKey: french.normalizedKey))
    #expect(manager.reservedLocales.map(\.identifier) == ["ja_JP"])

    await manager.downloadAsset(for: "ja_JP", currentSelection: "ja_JP")
    #expect(!manager.isDownloading)
    #expect(manager.downloadErrorDetail == nil)
  }

  @Test func cancelledReservationReadDoesNotPublishSuccess() async {
    let models = LocaleModels()
    let manager = models.manager()
    _ = await manager.loadLocales(currentSelection: "ja_JP")
    models.reserved.append(Locale(identifier: "fr-FR"))
    let read = SpeechPreparationSuspension<Bool>()
    models.beforeReservationRead = { _ = await read.wait() }

    let task = Task { await manager.downloadAsset(for: "fr-FR", currentSelection: "fr-FR") }
    await read.waitForArrival()
    #expect(manager.isDownloading)
    task.cancel()
    read.resume(returning: true)
    await task.value

    #expect(manager.reservedLocales.map(\.identifier) == ["ja_JP"])
    #expect(!manager.isDownloading)
    #expect(manager.downloadErrorDetail == nil)
  }

  @Test func nextSelectionUsesMenuOrderAndWrapsWithNormalizedIdentifiers() {
    let manager = SpeechAnalyzerLocaleManager()
    let items = ["fr-FR", "ja-JP", "en_US"].map {
      LocaleItem(
        identifier: $0, displayName: $0,
        normalizedKey: SpeechLocale.normalizationKey($0), isReserved: true)
    }
    #expect(manager.nextSelection(currentSelection: "fr-FR", items: items) == "ja-JP")
    #expect(manager.nextSelection(currentSelection: "ja-JP", items: items) == "en_US")
    #expect(manager.nextSelection(currentSelection: "en-US", items: items) == "fr-FR")
    #expect(manager.nextSelection(currentSelection: "de-DE", items: items) == "ja-JP")
    #expect(manager.nextSelection(currentSelection: "de-DE", items: [items[0]]) == "fr-FR")
    #expect(manager.nextSelection(currentSelection: "fr_FR", items: [items[0]]) == "fr-FR")
    #expect(manager.nextSelection(currentSelection: "en-US", items: []) == nil)
  }

  @Test func correctSelectionWhenSelectionInAll() {
    let manager = SpeechAnalyzerLocaleManager()
    let items = [
      LocaleItem(
        identifier: "en-US", displayName: "English (US)",
        normalizedKey: SpeechLocale.normalizationKey("en-US"), isReserved: false)
    ]
    let result = manager.correctSelection(currentSelection: "en-US", items: items)
    #expect(result == nil)
  }

  @Test func correctSelectionJaJPFallback() {
    let manager = SpeechAnalyzerLocaleManager()
    let items = [
      LocaleItem(
        identifier: "fr-FR", displayName: "French",
        normalizedKey: SpeechLocale.normalizationKey("fr-FR"), isReserved: true),
      LocaleItem(
        identifier: "ja-JP", displayName: "Japanese",
        normalizedKey: SpeechLocale.normalizationKey("ja-JP"), isReserved: true),
    ]
    let result = manager.correctSelection(currentSelection: "de-DE", items: items)
    #expect(result == "ja-JP")
  }

  @Test func correctSelectionFirstItemFallback() {
    let manager = SpeechAnalyzerLocaleManager()
    let items = [
      LocaleItem(
        identifier: "fr-FR", displayName: "French",
        normalizedKey: SpeechLocale.normalizationKey("fr-FR"), isReserved: true),
      LocaleItem(
        identifier: "de-DE", displayName: "German",
        normalizedKey: SpeechLocale.normalizationKey("de-DE"), isReserved: true),
    ]
    let result = manager.correctSelection(currentSelection: "zh-CN", items: items)
    #expect(result == "fr-FR")
  }

  @Test func correctSelectionEmptyItems() {
    let manager = SpeechAnalyzerLocaleManager()
    let result = manager.correctSelection(currentSelection: "en-US", items: [])
    #expect(result == nil)
  }

  @Test func correctSelectionNormalizedPriorityOverJaJP() {
    let manager = SpeechAnalyzerLocaleManager()
    let items = [
      LocaleItem(
        identifier: "ja-JP", displayName: "Japanese",
        normalizedKey: SpeechLocale.normalizationKey("ja-JP"), isReserved: true),
      LocaleItem(
        identifier: "en_US", displayName: "English (US)",
        normalizedKey: SpeechLocale.normalizationKey("en_US"), isReserved: true),
    ]
    let result = manager.correctSelection(currentSelection: "en-US", items: items)
    #expect(result == "en_US")
  }
}

@MainActor
private final class LocaleModels {
  let cache = SpeechModelVerificationCache()
  var reserved = [Locale(identifier: "ja_JP")]
  var beforeReservationRead: () async -> Void = {}
  var reservationRead: (() async -> [Locale])?
  var release: ((Locale) async -> Bool)?
  var installationRequests: [Locale] = []
  var installationRequest: (Locale) async throws -> (() async throws -> Void)? = { _ in nil }

  init() {
    cache.markVerified(
      localeKey: SpeechLocale.normalizationKey("ja_JP"), after: cache.releaseRevision)
  }

  func manager(haas: HaasModelInstallation = .temporary()) -> SpeechAnalyzerLocaleManager {
    SpeechAnalyzerLocaleManager(
      verificationCache: cache,
      dependencies: .init(
        supportedLocales: { ["ja_JP", "fr_FR"].map(Locale.init(identifier:)) },
        reservedLocales: {
          await self.beforeReservationRead()
          if let reservationRead = self.reservationRead { return await reservationRead() }
          return self.reserved
        },
        release: { locale in
          if let release = self.release { return await release(locale) }
          self.reserved.removeAll { $0 == locale }
          return true
        },
        installationRequest: { locale in
          self.installationRequests.append(locale)
          return try await self.installationRequest(locale)
        }
      ),
      haas: haas
    )
  }
}
