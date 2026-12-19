import AppKit
import Foundation
import KoechoCore
import Observation
import os

@MainActor @Observable
public final class HistoryStore {
  private let logger = Logger(subsystem: Logger.koechoSubsystem, category: "HistoryStore")
  private let fileURL: URL
  private var savedHistory = SavedHistory()
  public var entries: [HistoryEntry] { savedHistory.entries }
  public private(set) var isUnavailable = false
  public private(set) var hasSaveFailure = false
  @ObservationIgnored private var hasUnreportedAddFailure = false

  public enum SaveOutcome: Equatable {
    case skipped
    case saved
    case failed
  }

  public init(directoryURL: URL, legacyDirectoryURL: URL? = nil) {
    self.fileURL = directoryURL.appendingPathComponent("history.json")
    do {
      if let legacyDirectoryURL {
        try migrateLegacyHistory(from: legacyDirectoryURL.appendingPathComponent("history.json"))
      }
      savedHistory = SavedHistory(loadingFrom: fileURL) { error in
        logger.warning("Failed to load history: \(error.localizedDescription)")
        isUnavailable = true
      }
    } catch {
      logger.warning("Failed to migrate history: \(error.localizedDescription)")
      isUnavailable = true
    }
  }

  private func migrateLegacyHistory(from legacyFileURL: URL) throws {
    // A reachable destination is authoritative, including on case-insensitive volumes
    // where the old and new spellings already refer to the same file.
    guard try !Self.historyFileExists(at: fileURL) else { return }
    guard try Self.historyFileExists(at: legacyFileURL) else { return }
    try FileManager.default.createDirectory(
      at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
    )
    try FileManager.default.moveItem(at: legacyFileURL, to: fileURL)
  }

  private static func historyFileExists(at url: URL) throws -> Bool {
    do {
      return try url.checkResourceIsReachable()
    } catch let error as CocoaError
      where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile
    {
      return false
    }
  }

  @discardableResult
  public func add(text: String, settings: HistorySettings) -> SaveOutcome {
    guard settings.isHistoryEnabled, !isUnavailable else { return .skipped }
    var candidates = entries
    candidates.insert(HistoryEntry(text: text), at: 0)
    let outcome = saveReportingFailure(retainedEntries(from: candidates, settings: settings))
    if outcome == .failed { hasUnreportedAddFailure = true }
    return outcome
  }

  public func consumeAddFailure() -> Bool {
    guard hasUnreportedAddFailure else { return false }
    hasUnreportedAddFailure = false
    return true
  }

  @discardableResult
  public func clear() -> Bool {
    guard !isUnavailable else { return false }
    return saveAndPublish([])
  }

  public func deleteEntry(id: UUID) {
    guard !isUnavailable else { return }
    saveAndPublish(entries.filter { $0.id != id })
  }

  @discardableResult
  public func initializeUnavailableHistory() -> Bool {
    guard isUnavailable else { return true }
    guard saveAndPublish([]) else { return false }
    isUnavailable = false
    return true
  }

  public func copyToClipboard(
    entry: HistoryEntry, using pasteboard: NSPasteboard = .general
  ) -> Bool {
    copyToClipboard(entry: entry, using: pasteboard) { text, board in
      board.setString(text, forType: .string)
    }
  }

  func copyToClipboard(
    entry: HistoryEntry, using pasteboard: NSPasteboard,
    writeText: (String, NSPasteboard) -> Bool
  ) -> Bool {
    pasteboard.clearContents()
    return writeText(entry.text, pasteboard)
  }

  @discardableResult
  public func purge(settings: HistorySettings) -> SaveOutcome {
    guard !isUnavailable else { return .skipped }
    let retained = retainedEntries(from: entries, settings: settings)
    guard entries.isEmpty || retained.count < entries.count else { return .skipped }
    return saveReportingFailure(retained)
  }

  private func saveReportingFailure(_ entries: [HistoryEntry]) -> SaveOutcome {
    guard saveAndPublish(entries) else {
      hasSaveFailure = true
      return .failed
    }
    return .saved
  }

  private func retainedEntries(
    from candidates: [HistoryEntry], settings: HistorySettings
  ) -> [HistoryEntry] {
    var retained = candidates
    if let retentionDays = settings.historyRetentionDays,
      let cutoff = Calendar.current.date(byAdding: .day, value: -retentionDays, to: Date())
    {
      retained.removeAll { $0.timestamp < cutoff }
    }
    if let maxCount = settings.historyMaxCount, retained.count > maxCount {
      retained = Array(retained.prefix(maxCount))
    }
    return retained
  }

  @discardableResult
  private func saveAndPublish(_ savedEntries: [HistoryEntry]) -> Bool {
    do {
      savedHistory = try savedHistory.saving(savedEntries, to: fileURL)
      hasSaveFailure = false
      return true
    } catch {
      logger.error("Failed to save history: \(error.localizedDescription)")
      return false
    }
  }

  private struct SavedHistory: Equatable {
    private(set) var entries: [HistoryEntry] = []

    init(loadingFrom fileURL: URL? = nil, onFailure: (Error) -> Void = { _ in }) {
      guard let fileURL else { return }
      do {
        let data = try Data(contentsOf: fileURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        entries = try decoder.decode([HistoryEntry].self, from: data)
      } catch let error as CocoaError
        where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile
      {
        return
      } catch {
        onFailure(error)
      }
    }

    func saving(_ savedEntries: [HistoryEntry], to fileURL: URL) throws -> Self {
      let directory = fileURL.deletingLastPathComponent()
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      let encoder = JSONEncoder()
      encoder.dateEncodingStrategy = .iso8601
      encoder.outputFormatting = .prettyPrinted
      let data = try encoder.encode(savedEntries)
      try data.write(to: fileURL, options: .atomic)
      var savedHistory = self
      savedHistory.entries = savedEntries
      return savedHistory
    }
  }
}
