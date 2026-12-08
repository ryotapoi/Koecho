import AppKit
import Foundation
import KoechoCore
import Observation
import os

@MainActor @Observable
public final class HistoryStore {
  private let logger = Logger(subsystem: Logger.koechoSubsystem, category: "HistoryStore")
  private let fileURL: URL
  public private(set) var entries: [HistoryEntry] = []
  public private(set) var isUnavailable = false

  public init(directoryURL: URL, legacyDirectoryURL: URL? = nil) {
    self.fileURL = directoryURL.appendingPathComponent("history.json")
    do {
      if let legacyDirectoryURL {
        try migrateLegacyHistory(from: legacyDirectoryURL.appendingPathComponent("history.json"))
      }
      load()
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

  public func add(text: String, settings: HistorySettings) {
    guard settings.isHistoryEnabled, !isUnavailable else { return }
    var candidates = entries
    candidates.insert(HistoryEntry(text: text), at: 0)
    saveAndPublish(retainedEntries(from: candidates, settings: settings))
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

  public func purge(settings: HistorySettings) {
    guard !isUnavailable else { return }
    let retained = retainedEntries(from: entries, settings: settings)
    guard entries.isEmpty || retained.count < entries.count else { return }
    saveAndPublish(retained)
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

  private func load() {
    do {
      let data = try Data(contentsOf: fileURL)
      let decoder = JSONDecoder()
      decoder.dateDecodingStrategy = .iso8601
      entries = try decoder.decode([HistoryEntry].self, from: data)
    } catch {
      if let cocoaError = error as? CocoaError,
        cocoaError.code == .fileNoSuchFile || cocoaError.code == .fileReadNoSuchFile
      {
        entries = []
        return
      }
      logger.warning("Failed to load history: \(error.localizedDescription)")
      entries = []
      isUnavailable = true
    }
  }

  @discardableResult
  private func saveAndPublish(_ savedEntries: [HistoryEntry]) -> Bool {
    let directory = fileURL.deletingLastPathComponent()
    do {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      let encoder = JSONEncoder()
      encoder.dateEncodingStrategy = .iso8601
      encoder.outputFormatting = .prettyPrinted
      let data = try encoder.encode(savedEntries)
      try data.write(to: fileURL, options: .atomic)
      entries = savedEntries
      return true
    } catch {
      logger.error("Failed to save history: \(error.localizedDescription)")
      return false
    }
  }
}
