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
      models.cache.markVerified(localeKey: SpeechLocale.normalizationKey("fr-FR"))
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
    models.cache.markVerified(localeKey: french.normalizedKey)
    models.installationRequest = { [unowned models, weak manager] _ in
      #expect(manager?.isDownloading == false)
      return { models.reserved.append(Locale(identifier: "fr-FR")) }
    }

    try await manager.downloadLocale(french)

    #expect(models.installationRequests.count == 1)
    #expect(manager.reservedLocales.contains { $0.identifier == french.identifier })
    #expect(manager.allLocales.first { $0.identifier == french.identifier }?.isReserved == true)
  }

  @Test(arguments: [false, true], [false, true])
  func earlierPreparationDoesNotChangeCurrentDownloadDisplay(
    earlierFails: Bool, currentFails: Bool
  ) async {
    let models = LocaleModels()
    let manager = models.manager()
    models.cache.invalidate(for: Locale(identifier: "ja_JP"))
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
      LocaleItem(identifier: $0, displayName: $0,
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

  // MARK: - correctSelection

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
  var installationRequests: [Locale] = []
  var installationRequest: (Locale) async throws -> (() async throws -> Void)? = { _ in nil }

  func manager() -> SpeechAnalyzerLocaleManager {
    cache.markVerified(localeKey: SpeechLocale.normalizationKey("ja_JP"))
    return SpeechAnalyzerLocaleManager(
      verificationCache: cache,
      dependencies: .init(
        supportedLocales: { ["ja_JP", "fr_FR"].map(Locale.init(identifier:)) },
        reservedLocales: {
          await self.beforeReservationRead()
          return self.reserved
        },
        installationRequest: { locale in
          self.installationRequests.append(locale)
          return try await self.installationRequest(locale)
        }
      )
    )
  }
}
