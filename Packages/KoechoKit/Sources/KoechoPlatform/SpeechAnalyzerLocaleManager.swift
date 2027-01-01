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
    identifier == SpeechLocale.haasJapanese ? displayName : "\(displayName) (\(identifier))"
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
  public let haas: HaasModelInstallation

  public static var haasJapanese: LocaleItem {
    LocaleItem(
      identifier: SpeechLocale.haasJapanese, displayName: String(localized: "Japanese (Haas)"),
      normalizedKey: SpeechLocale.haasJapanese, isReserved: true
    )
  }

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

  private var supportedLocales: [LocaleItem] = []
  private var reservations: [LocaleItem]
  @ObservationIgnored private var refreshRevision: UInt64 = 0
  @ObservationIgnored private var publishedRefreshRevision: UInt64 = 0

  public var allLocales: [LocaleItem] {
    let reservedKeys = Set(reservations.map(\.normalizedKey))
    return supportedLocales.map { item in
      var item = item
      item.isReserved = reservedKeys.contains(item.normalizedKey)
      return item
    }
  }
  public private(set) var isLoading = true

  private enum SelectionDownload: Equatable {
    case idle
    case preparing(showsProgress: Bool)
    case failed(String)
  }

  @ObservationIgnored private var downloadOwner = AsyncOperationOwner()
  private var selectionDownload: SelectionDownload = .idle

  public var isDownloading: Bool {
    if case .preparing(showsProgress: true) = selectionDownload { return true }
    return false
  }

  public var downloadErrorDetail: String? {
    if case .failed(let detail) = selectionDownload { return detail }
    return nil
  }

  public convenience init(initialReservations: [LocaleItem] = [], haas: HaasModelInstallation? = nil) {
    self.init(verificationCache: .shared, initialReservations: initialReservations, haas: haas ?? .temporary())
  }

  init(
    verificationCache: SpeechModelVerificationCache,
    dependencies: Dependencies = Dependencies(),
    initialReservations: [LocaleItem] = [],
    haas: HaasModelInstallation = .temporary()
  ) {
    self.verificationCache = verificationCache
    self.dependencies = dependencies
    self.haas = haas
    reservations = initialReservations
  }

  public var reservedLocales: [LocaleItem] {
    let apple = reservations.map { reservation in
      guard
        var item = supportedLocales.first(where: {
          $0.normalizedKey == reservation.normalizedKey
        })
      else { return reservation }
      item.isReserved = true
      return item
    }
    guard haas.state == .installed else { return apple }
    return (apple + [Self.haasJapanese]).sorted(by: Self.localeOrder)
  }

  public func loadLocales(currentSelection: String) async -> String? {
    let revision = verificationCache.releaseRevision
    async let supported = dependencies.supportedLocales()
    await refreshReservations()
    let items = localeItems(await supported, isReserved: false)
    guard !Task.isCancelled else { return nil }

    supportedLocales = items
    let selectable = if currentSelection == SpeechLocale.haasJapanese, haas.state != .installed {
      reservedLocales.isEmpty ? items : reservedLocales
    } else {
      items + (haas.state == .installed ? [Self.haasJapanese] : [])
    }
    let correctedSelection = correctSelection(currentSelection: currentSelection, items: selectable)

    isLoading = false

    let effectiveSelection = correctedSelection ?? currentSelection
    let selectionKey = SpeechLocale.normalizationKey(effectiveSelection)
    guard !verificationCache.wasReleased(localeKey: selectionKey, after: revision)
    else { return nil }

    await downloadAsset(for: effectiveSelection, currentSelection: effectiveSelection)

    guard !verificationCache.wasReleased(localeKey: selectionKey, after: revision)
    else { return nil }

    return correctedSelection
  }

  public func refreshReservedList(currentSelection: String) async -> String? {
    let revision = verificationCache.releaseRevision
    guard await refreshReservations() else { return nil }

    guard !reservedLocales.isEmpty else {
      if currentSelection == SpeechLocale.haasJapanese {
        return correctSelection(currentSelection: currentSelection, items: allLocales) ?? "ja-JP"
      }
      let selectionKey = SpeechLocale.normalizationKey(currentSelection)
      if !verificationCache.wasReleased(localeKey: selectionKey, after: revision) {
        await downloadAsset(for: currentSelection, currentSelection: currentSelection)
      }
      return nil
    }
    return correctSelection(currentSelection: currentSelection, items: reservedLocales)
  }

  @discardableResult
  public func refreshReservations() async -> Bool {
    guard !Task.isCancelled else { return false }
    refreshRevision += 1
    let revision = refreshRevision
    let reserved = await currentReservations()
    guard !Task.isCancelled, revision > publishedRefreshRevision else { return false }
    publishedRefreshRevision = revision
    reservations = localeItems(reserved, isReserved: true)
    return true
  }

  public func downloadAsset(for identifier: String, currentSelection: String) async {
    let localeKey = SpeechLocale.normalizationKey(identifier)
    guard !Task.isCancelled, SpeechLocale.normalizationKey(currentSelection) == localeKey
    else { return }

    let token = downloadOwner.begin()
    if identifier == SpeechLocale.haasJapanese {
      selectionDownload = .idle
      return
    }
    let isVerified = verificationCache.isVerified(localeKey: localeKey)
    selectionDownload = .preparing(showsProgress: !isVerified)

    var completion: SelectionDownload = .idle
    do {
      try await prepareModel(for: identifier, localeKey: localeKey, useCachedVerification: true)
    } catch {
      if !Task.isCancelled { completion = .failed(error.localizedDescription) }
    }

    downloadOwner.applyIfCurrent(token) {
      downloadOwner.invalidate()
      selectionDownload = completion
    }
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
        await refreshReservations()
        return .stillReserved
      }
    }

    verificationCache.recordRelease(localeKey: targetKey)
    reservations.removeAll { $0.normalizedKey == targetKey }
    return .released
  }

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

  private func localeItems(_ locales: [Locale], isReserved: Bool) -> [LocaleItem] {
    locales.map { locale in
      let identifier = locale.identifier
      let displayName = Locale.current.localizedString(forIdentifier: identifier) ?? identifier
      return LocaleItem(
        identifier: identifier,
        displayName: displayName,
        normalizedKey: SpeechLocale.normalizationKey(locale),
        isReserved: isReserved
      )
    }.sorted(by: Self.localeOrder)
  }

  private nonisolated static func localeOrder(_ left: LocaleItem, _ right: LocaleItem) -> Bool {
    left.displayName.localizedCaseInsensitiveCompare(right.displayName) == .orderedAscending
  }

  private struct ReservationSnapshot {
    let revision: UInt64
    let locales: [Locale]
  }

  private func readReservations() async -> ReservationSnapshot {
    let revision = verificationCache.releaseRevision
    return ReservationSnapshot(revision: revision, locales: await dependencies.reservedLocales())
  }

  private func currentReservations() async -> [Locale] {
    var snapshot = await readReservations()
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
    await refreshReservations()
    try Task.checkCancellation()
  }
}
