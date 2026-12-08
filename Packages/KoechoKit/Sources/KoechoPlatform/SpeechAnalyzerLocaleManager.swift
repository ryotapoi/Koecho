import Foundation
import KoechoCore
import Observation
import Speech
import os

public struct LocaleItem: Identifiable, Sendable, Equatable {
  public let identifier: String
  public let displayName: String
  public let normalizedKey: String
  public var isReserved: Bool
  public var id: String { identifier }

  public var displayLabel: String {
    "\(displayName) (\(identifier))"
  }

  public init(
    identifier: String, displayName: String, normalizedKey: String,
    isReserved: Bool
  ) {
    self.identifier = identifier
    self.displayName = displayName
    self.normalizedKey = normalizedKey
    self.isReserved = isReserved
  }
}

@MainActor @Observable
public final class SpeechAnalyzerLocaleManager {
  private let logger = Logger(
    subsystem: Logger.koechoSubsystem, category: "SpeechAnalyzerLocaleManager")
  private let verificationCache: SpeechModelVerificationCache
  private let dependencies: Dependencies

  struct Dependencies {
    var supportedLocales: @MainActor () async -> [Locale] = {
      await DictationTranscriber.supportedLocales
    }
    var reservedLocales: @MainActor () async -> [Locale] = {
      await AssetInventory.reservedLocales
    }
    var release: @MainActor (Locale) async -> Bool = {
      await AssetInventory.release(reservedLocale: $0)
    }
    var installationRequest: @MainActor (Locale) async throws -> (() async throws -> Void)? = {
      locale in
      let transcriber = DictationTranscriber(
        locale: locale, preset: SpeechAnalyzerEngine.defaultPreset)
      return try await SpeechModelPreparation.installationRequest(for: transcriber)
    }
  }

  public private(set) var allLocales: [LocaleItem] = []
  public private(set) var isLoading = true

  private enum SelectionDownload: Equatable {
    case idle
    case preparing(id: UUID, showsProgress: Bool)
    case failed(String)
  }

  private var selectionDownload: SelectionDownload = .idle

  public var isDownloading: Bool {
    if case .preparing(_, showsProgress: true) = selectionDownload { return true }
    return false
  }

  public var downloadErrorDetail: String? {
    if case .failed(let detail) = selectionDownload { return detail }
    return nil
  }

  public convenience init() {
    self.init(verificationCache: .shared)
  }

  init(verificationCache: SpeechModelVerificationCache, dependencies: Dependencies = Dependencies())
  {
    self.verificationCache = verificationCache
    self.dependencies = dependencies
  }

  public var reservedLocales: [LocaleItem] {
    allLocales.filter { $0.isReserved }
  }

  public func loadLocales(currentSelection: String) async -> String? {
    async let supportedTask = dependencies.supportedLocales()
    let reservations = await readReservations()
    let supported = await supportedTask
    let reservedKeys = Set(
      await currentReservations(startingWith: reservations).map {
        SpeechLocale.normalizationKey($0)
      })

    var items = supported.map { locale -> LocaleItem in
      let key = SpeechLocale.normalizationKey(locale)
      return makeLocaleItem(
        from: locale, normalizedKey: key, isReserved: reservedKeys.contains(key))
    }
    items.sort { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }

    allLocales = items

    let correctedSelection = correctSelection(currentSelection: currentSelection, items: items)

    isLoading = false

    let effectiveSelection = correctedSelection ?? currentSelection
    let selectionKey = SpeechLocale.normalizationKey(effectiveSelection)
    guard !verificationCache.wasReleased(localeKey: selectionKey, after: reservations.revision)
    else { return nil }

    await downloadAsset(for: effectiveSelection, currentSelection: effectiveSelection)

    guard !verificationCache.wasReleased(localeKey: selectionKey, after: reservations.revision)
    else { return nil }

    return correctedSelection
  }

  public func refreshReservedList(currentSelection: String) async -> String? {
    let revision = verificationCache.releaseRevision
    let reservedKeys = Set(await currentReservations().map { SpeechLocale.normalizationKey($0) })

    for i in allLocales.indices {
      allLocales[i].isReserved = reservedKeys.contains(allLocales[i].normalizedKey)
    }

    let reservedItems = reservedLocales
    guard !reservedItems.isEmpty else {
      let selectionKey = SpeechLocale.normalizationKey(currentSelection)
      if !verificationCache.wasReleased(localeKey: selectionKey, after: revision) {
        await downloadAsset(for: currentSelection, currentSelection: currentSelection)
      }
      return nil
    }
    return correctSelection(currentSelection: currentSelection, items: reservedItems)
  }

  public func downloadAsset(for identifier: String, currentSelection: String) async {
    let localeKey = SpeechLocale.normalizationKey(identifier)
    guard !Task.isCancelled, SpeechLocale.normalizationKey(currentSelection) == localeKey
    else { return }

    let isVerified = verificationCache.isVerified(localeKey: localeKey)
    let requestID = UUID()
    selectionDownload = .preparing(id: requestID, showsProgress: !isVerified)

    var completion: SelectionDownload = .idle
    do {
      try await prepareModel(for: identifier, localeKey: localeKey, useCachedVerification: true)
    } catch {
      if !Task.isCancelled { completion = .failed(error.localizedDescription) }
    }

    guard case .preparing(let activeID, _) = selectionDownload, activeID == requestID else {
      return
    }
    selectionDownload = completion
  }

  public func downloadLocale(_ item: LocaleItem) async throws {
    let localeKey = SpeechLocale.normalizationKey(item.identifier)
    try await prepareModel(for: item.identifier, localeKey: localeKey, useCachedVerification: false)
  }

  public enum ReleaseResult: Equatable, Sendable {
    case released
    case stillReserved
  }

  public func releaseLocale(_ item: LocaleItem) async -> ReleaseResult {
    let targetKey = SpeechLocale.normalizationKey(item.identifier)
    let matches: (Locale) -> Bool = { SpeechLocale.normalizationKey($0) == targetKey }
    let reserved = await currentReservations()

    if let reservedLocale = reserved.first(where: matches) {
      let didRelease = await dependencies.release(reservedLocale)
      if !didRelease, await currentReservations().contains(where: matches) {
        setReservation(true, for: targetKey)
        return .stillReserved
      }
    }

    verificationCache.recordRelease(localeKey: targetKey)
    setReservation(false, for: targetKey)
    return .released
  }

  public func refreshMenuLocales() async -> [LocaleItem] {
    let reserved = await currentReservations()
    return reserved.map { locale in
      let key = SpeechLocale.normalizationKey(locale)
      return makeLocaleItem(from: locale, normalizedKey: key, isReserved: true)
    }.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
  }

  /// Canonical stale-selection correction: returns a replacement identifier
  /// when `currentSelection` matches no item (normalized match wins, then
  /// ja-JP, then the first item), or nil when the selection is already valid.
  public func correctSelection(currentSelection: String, items: [LocaleItem]) -> String? {
    guard !items.isEmpty else { return nil }
    let allIdentifiers = Set(items.map(\.identifier))
    if allIdentifiers.contains(currentSelection) {
      return nil
    }
    if let match = findNormalizedMatch(for: currentSelection, in: items) {
      return match.identifier
    }
    if let match = findNormalizedMatch(for: "ja-JP", in: items) {
      return match.identifier
    }
    return items[0].identifier
  }

  /// Advances in menu order, correcting a stale selection before cycling.
  public func nextSelection(currentSelection: String, items: [LocaleItem]) -> String? {
    guard !items.isEmpty else { return nil }
    let key = SpeechLocale.normalizationKey(currentSelection)
    guard let index = items.firstIndex(where: { $0.normalizedKey == key }) else {
      return correctSelection(currentSelection: currentSelection, items: items)
    }
    return items[(index + 1) % items.count].identifier
  }

  public func findNormalizedMatch(for identifier: String, in items: [LocaleItem]) -> LocaleItem? {
    let sourceKey = SpeechLocale.normalizationKey(identifier)
    return items.first { $0.normalizedKey == sourceKey }
  }

  private func makeLocaleItem(from locale: Locale, normalizedKey: String, isReserved: Bool)
    -> LocaleItem
  {
    let identifier = locale.identifier
    let displayName = Locale.current.localizedString(forIdentifier: identifier) ?? identifier
    return LocaleItem(
      identifier: identifier,
      displayName: displayName,
      normalizedKey: normalizedKey,
      isReserved: isReserved
    )
  }

  private struct ReservationSnapshot {
    let revision: UInt64
    let locales: [Locale]
  }

  private func readReservations() async -> ReservationSnapshot {
    let revision = verificationCache.releaseRevision
    return ReservationSnapshot(revision: revision, locales: await dependencies.reservedLocales())
  }

  private func currentReservations(startingWith initial: ReservationSnapshot? = nil) async
    -> [Locale]
  {
    var snapshot: ReservationSnapshot
    if let initial {
      snapshot = initial
    } else {
      snapshot = await readReservations()
    }
    while snapshot.revision != verificationCache.releaseRevision {
      snapshot = await readReservations()
    }
    return snapshot.locales
  }

  private func prepareModel(for identifier: String, localeKey: String, useCachedVerification: Bool)
    async throws
  {
    let revision = verificationCache.releaseRevision
    try await SpeechModelPreparation.ensureModelAvailable(
      localeKey: localeKey,
      verificationCache: verificationCache,
      useCachedVerification: useCachedVerification,
      installationRequest: {
        try await dependencies.installationRequest(Locale(identifier: identifier))
      }
    )
    try Task.checkCancellation()
    guard !verificationCache.wasReleased(localeKey: localeKey, after: revision) else { return }
    let reserved = await dependencies.reservedLocales()
    try Task.checkCancellation()
    guard !verificationCache.wasReleased(localeKey: localeKey, after: revision) else { return }

    setReservation(
      reserved.contains { SpeechLocale.normalizationKey($0) == localeKey }, for: localeKey)
  }

  private func setReservation(_ isReserved: Bool, for localeKey: String) {
    for index in allLocales.indices
    where allLocales[index].normalizedKey == localeKey && allLocales[index].isReserved != isReserved
    {
      allLocales[index].isReserved = isReserved
    }
  }
}
