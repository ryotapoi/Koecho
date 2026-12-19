import AppKit
import Foundation
import KoechoCore
import Testing

@testable import KoechoPlatform

@MainActor
@Suite(.serialized)
struct HistoryStoreTests {
  private func makeTempDirectory() -> URL {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("koecho-test-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }

  private func makeSettings(
    isHistoryEnabled: Bool = true,
    historyMaxCount: Int = 500,
    historyRetentionDays: Int = 30
  ) -> HistorySettings {
    let defaults = UserDefaults(suiteName: "test-\(UUID().uuidString)")!
    let settings = HistorySettings(defaults: defaults)
    settings.isHistoryEnabled = isHistoryEnabled
    settings.historyMaxCount = historyMaxCount
    settings.historyRetentionDays = historyRetentionDays
    return settings
  }

  @Test func migrationHandlesActualFilesystemCaseSemantics() throws {
    // CHANGE-VERIFY: Allow the same filesystem contract test on a dedicated case-sensitive image.
    let base = ProcessInfo.processInfo.environment["KOECHO_HISTORY_TEST_ROOT"]
      .map { URL(fileURLWithPath: $0) } ?? FileManager.default.temporaryDirectory
    let root = base.appendingPathComponent("koecho-case-fixture-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let legacy = root.appendingPathComponent("com.ryotapoi.koecho")
    let destination = root.appendingPathComponent("com.ryotapoi.Koecho")
    HistoryStore(directoryURL: legacy).add(text: "preserved", settings: makeSettings())
    let oldFile = legacy.appendingPathComponent("history.json")
    let before = try Data(contentsOf: oldFile)
    let aliasedBeforeMigration = FileManager.default.fileExists(
      atPath: destination.appendingPathComponent("history.json").path
    )
    let store = HistoryStore(directoryURL: destination, legacyDirectoryURL: legacy)
    #expect(!store.isUnavailable)
    #expect(store.entries.map(\.text) == ["preserved"])
    #expect(try Data(contentsOf: destination.appendingPathComponent("history.json")) == before)
    #expect(FileManager.default.fileExists(atPath: oldFile.path) == aliasedBeforeMigration)
    #expect(HistoryStore(directoryURL: destination, legacyDirectoryURL: legacy).entries.map(\.text) == ["preserved"])
  }

  @Test func legacyMigrationPersistsAndDoesNotRestoreClearedHistory() throws {
    let root = makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let legacy = root.appendingPathComponent("legacy")
    let destination = root.appendingPathComponent("destination")
    let settings = makeSettings()
    HistoryStore(directoryURL: legacy).add(text: "legacy", settings: settings)
    let unrelated = legacy.appendingPathComponent("unrelated.txt")
    try Data("keep".utf8).write(to: unrelated)
    let store = HistoryStore(directoryURL: destination, legacyDirectoryURL: legacy)
    #expect(!store.isUnavailable)
    #expect(store.entries.map(\.text) == ["legacy"])
    #expect(HistoryStore(directoryURL: destination).entries.map(\.text) == ["legacy"])
    #expect(try Data(contentsOf: unrelated) == Data("keep".utf8))
    #expect(store.clear())
    // A leftover old file must never override the authoritative destination.
    HistoryStore(directoryURL: legacy).add(text: "stale", settings: settings)
    let oldData = try Data(contentsOf: legacy.appendingPathComponent("history.json"))
    let reloaded = HistoryStore(directoryURL: destination, legacyDirectoryURL: legacy)
    #expect(!reloaded.isUnavailable)
    #expect(reloaded.entries.isEmpty)
    #expect(try Data(contentsOf: legacy.appendingPathComponent("history.json")) == oldData)
  }

  @Test func corruptLegacyRemainsProtectedUntilExplicitInitialization() throws {
    let root = makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let legacy = root.appendingPathComponent("legacy")
    let destination = root.appendingPathComponent("destination")
    try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
    let corrupt = Data("invalid JSON".utf8)
    try corrupt.write(to: legacy.appendingPathComponent("history.json"))
    let store = HistoryStore(directoryURL: destination, legacyDirectoryURL: legacy)
    #expect(store.isUnavailable)
    store.purge(settings: makeSettings(historyMaxCount: 1, historyRetentionDays: 1))
    store.add(text: "blocked", settings: makeSettings())
    #expect(!store.clear())
    #expect(try Data(contentsOf: destination.appendingPathComponent("history.json")) == corrupt)
    #expect(store.initializeUnavailableHistory())
    #expect(!HistoryStore(directoryURL: destination, legacyDirectoryURL: legacy).isUnavailable)
  }

  @Test func migrationFailureProtectsLegacyAndDoesNotCreateEmptyDestination() throws {
    let root = makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let legacy = root.appendingPathComponent("legacy")
    HistoryStore(directoryURL: legacy).add(text: "keep", settings: makeSettings())
    let oldFile = legacy.appendingPathComponent("history.json")
    let oldData = try Data(contentsOf: oldFile)
    let blocker = root.appendingPathComponent("blocked")
    try Data("file instead of directory".utf8).write(to: blocker)
    let destination = blocker.appendingPathComponent("destination")
    let store = HistoryStore(directoryURL: destination, legacyDirectoryURL: legacy)
    #expect(store.isUnavailable)
    store.purge(settings: makeSettings(historyMaxCount: 1, historyRetentionDays: 1))
    store.add(text: "blocked", settings: makeSettings())
    store.deleteEntry(id: UUID())
    #expect(!store.clear())
    #expect(!store.initializeUnavailableHistory())
    #expect(try Data(contentsOf: oldFile) == oldData)
    // Removing the fixture obstruction allows the explicit reset; the old file
    // then remains ignored on subsequent launches.
    try FileManager.default.removeItem(at: blocker)
    #expect(store.initializeUnavailableHistory())
    #expect(HistoryStore(directoryURL: destination, legacyDirectoryURL: legacy).entries.isEmpty)
    #expect(try Data(contentsOf: oldFile) == oldData)
  }

  @Test func addInsertsEntry() {
    let dir = makeTempDirectory()
    let store = HistoryStore(directoryURL: dir)
    let settings = makeSettings()
    #expect(!store.isUnavailable)
    store.add(text: "hello", settings: settings)
    #expect(store.entries.count == 1)
    #expect(store.entries[0].text == "hello")
  }

  @Test func addWhenDisabledIsNoop() {
    let dir = makeTempDirectory()
    let store = HistoryStore(directoryURL: dir)
    let settings = makeSettings(isHistoryEnabled: false)
    store.add(text: "hello", settings: settings)
    #expect(store.entries.isEmpty)
  }

  @Test func retentionDaysPurge() {
    let dir = makeTempDirectory()
    let oldDate = Calendar.current.date(byAdding: .day, value: -31, to: Date())!
    let oldEntry = HistoryEntry(text: "old", timestamp: oldDate)
    let recentEntry = HistoryEntry(text: "recent", timestamp: Date())
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    let data = try! encoder.encode([recentEntry, oldEntry])
    let fileURL = dir.appendingPathComponent("history.json")
    try! data.write(to: fileURL, options: .atomic)
    let store = HistoryStore(directoryURL: dir)
    let settings = makeSettings(historyRetentionDays: 30)
    store.purge(settings: settings)
    #expect(store.entries.count == 1)
    #expect(store.entries[0].text == "recent")
  }

  @Test func unreadableRetentionProtectsOnlyAgeUntilExplicitlySet() throws {
    let directory = makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let suite = "test-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set("unreadable", forKey: "historyRetentionDays")
    defaults.set(2, forKey: "historyMaxCount")
    let oldDate = Date().addingTimeInterval(-60 * 86_400)
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    let file = directory.appendingPathComponent("history.json")
    try encoder.encode([
      HistoryEntry(text: "old", timestamp: oldDate),
      HistoryEntry(text: "older", timestamp: oldDate.addingTimeInterval(-86_400)),
    ]).write(to: file)

    let settings = HistorySettings(defaults: defaults)
    let store = HistoryStore(directoryURL: directory)
    #expect(settings.loadFailures == [.historyRetentionDays])
    #expect(settings.historyRetentionDays == nil)
    store.purge(settings: settings)
    #expect(store.entries.map(\.text) == ["old", "older"])
    store.add(text: "new", settings: settings)
    #expect(store.entries.map(\.text) == ["new", "old"])
    settings.isHistoryEnabled = false
    #expect(defaults.string(forKey: "historyRetentionDays") == "unreadable")

    let reloadedSettings = HistorySettings(defaults: try #require(UserDefaults(suiteName: suite)))
    let reloadedStore = HistoryStore(directoryURL: directory)
    #expect(reloadedSettings.loadFailures == [.historyRetentionDays])
    reloadedStore.purge(settings: reloadedSettings)
    #expect(reloadedStore.entries.map(\.text) == ["new", "old"])

    reloadedSettings.historyRetentionDays = HistorySettings.defaultRetentionDays
    let repairedSettings = HistorySettings(defaults: try #require(UserDefaults(suiteName: suite)))
    #expect(repairedSettings.loadFailures.isEmpty)
    reloadedStore.purge(settings: repairedSettings)
    #expect(HistoryStore(directoryURL: directory).entries.map(\.text) == ["new"])
  }

  @Test func unreadableMaxCountProtectsOnlyCountUntilExplicitlySet() throws {
    let directory = makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let suite = "test-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(true, forKey: "historyMaxCount")
    let recent = (0...HistorySettings.defaultMaxCount).map { HistoryEntry(text: String($0)) }
    let expired = HistoryEntry(text: "expired", timestamp: Date().addingTimeInterval(-60 * 86_400))
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    try encoder.encode(recent + [expired]).write(to: directory.appendingPathComponent("history.json"))

    let settings = HistorySettings(defaults: defaults)
    let store = HistoryStore(directoryURL: directory)
    #expect(settings.loadFailures == [.historyMaxCount])
    #expect(settings.historyMaxCount == nil)
    store.purge(settings: settings)
    #expect(store.entries.map(\.id) == recent.map(\.id))
    settings.historyRetentionDays = 7

    let reloadedSettings = HistorySettings(defaults: try #require(UserDefaults(suiteName: suite)))
    let reloadedStore = HistoryStore(directoryURL: directory)
    #expect(reloadedSettings.loadFailures == [.historyMaxCount])
    reloadedStore.add(text: "new", settings: reloadedSettings)
    #expect(reloadedStore.entries.map(\.text) == ["new"] + recent.map(\.text))
    reloadedSettings.historyMaxCount = HistorySettings.defaultMaxCount
    let repairedSettings = HistorySettings(defaults: try #require(UserDefaults(suiteName: suite)))
    #expect(repairedSettings.loadFailures.isEmpty)
    reloadedStore.purge(settings: repairedSettings)
    #expect(HistoryStore(directoryURL: directory).entries.count == HistorySettings.defaultMaxCount)
  }

  @Test func clear() {
    let dir = makeTempDirectory()
    let store = HistoryStore(directoryURL: dir)
    let settings = makeSettings()
    store.add(text: "a", settings: settings)
    store.add(text: "b", settings: settings)
    #expect(store.clear())
    #expect(store.entries.isEmpty)
    let store2 = HistoryStore(directoryURL: dir)
    #expect(store2.entries.isEmpty)
  }

  @Test func failedClearPreservesReadableHistoryAndCanBeRetried() throws {
    let dir = makeTempDirectory()
    defer {
      try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
      try? FileManager.default.removeItem(at: dir)
    }
    let fileURL = dir.appendingPathComponent("history.json")
    let settings = makeSettings()
    let initialStore = HistoryStore(directoryURL: dir)
    initialStore.add(text: "retained history", settings: settings)
    let store = HistoryStore(directoryURL: dir)
    let loadedEntries = store.entries
    let original = try Data(contentsOf: fileURL)

    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: dir.path)
    #expect(!store.clear())
    #expect(store.entries == loadedEntries)
    #expect(!store.isUnavailable)
    #expect(try Data(contentsOf: fileURL) == original)
    let reloaded = HistoryStore(directoryURL: dir)
    #expect(reloaded.entries == loadedEntries)
    #expect(!reloaded.isUnavailable)

    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
    #expect(store.clear())
    #expect(store.entries.isEmpty)
    let cleared = HistoryStore(directoryURL: dir)
    #expect(cleared.entries.isEmpty)
    #expect(!cleared.isUnavailable)
  }

  private enum HistoryMutation: CaseIterable, Sendable {
    case add
    case purge
    case delete
  }

  @Test(arguments: HistoryMutation.allCases)
  private func failedMutationPreservesSavedHistoryAndCanBeRetried(_ mutation: HistoryMutation)
    throws
  {
    let dir = makeTempDirectory()
    defer {
      try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
      try? FileManager.default.removeItem(at: dir)
    }
    let fileURL = dir.appendingPathComponent("history.json")
    let recent = HistoryEntry(text: "recent")
    let expired = HistoryEntry(text: "expired", timestamp: Date().addingTimeInterval(-60 * 86_400))
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    let original = try encoder.encode([recent, expired])
    try original.write(to: fileURL)
    let store = HistoryStore(directoryURL: dir)
    let savedEntries = store.entries
    try #require(savedEntries.map(\.id) == [recent.id, expired.id])

    let suite = "test-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = HistorySettings(defaults: defaults)
    settings.isHistoryEnabled = true
    settings.historyMaxCount = 2
    settings.historyRetentionDays = 30

    func applyMutation(expecting outcome: HistoryStore.SaveOutcome) {
      switch mutation {
      case .add:
        #expect(store.add(text: "new", settings: settings) == outcome)
      case .purge:
        #expect(store.purge(settings: settings) == outcome)
      case .delete:
        store.deleteEntry(id: recent.id)
      }
    }

    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: dir.path)
    applyMutation(expecting: .failed)
    #expect(store.entries == savedEntries)
    #expect(try Data(contentsOf: fileURL) == original)
    #expect(!store.isUnavailable)
    #expect(store.hasSaveFailure == (mutation != .delete))

    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
    applyMutation(expecting: .saved)
    #expect(!store.hasSaveFailure)
    let expectedTexts =
      switch mutation {
      case .add: ["new", "recent"]
      case .purge: ["recent"]
      case .delete: ["expired"]
      }
    #expect(store.entries.map(\.text) == expectedTexts)
    let reloaded = HistoryStore(directoryURL: dir)
    #expect(reloaded.entries.map(\.text) == expectedTexts)
    #expect(reloaded.entries.map(\.id) == store.entries.map(\.id))
  }

  @Test func deleteEntry() {
    let dir = makeTempDirectory()
    let store = HistoryStore(directoryURL: dir)
    let settings = makeSettings()
    store.add(text: "keep", settings: settings)
    store.add(text: "delete", settings: settings)
    let deleteID = store.entries[0].id
    store.deleteEntry(id: deleteID)
    #expect(store.entries.count == 1)
    #expect(store.entries[0].text == "keep")
  }

  @Test func corruptedJSONProtectsOriginalFileFromAllMutations() {
    let dir = makeTempDirectory()
    let fileURL = dir.appendingPathComponent("history.json")
    let original = Data("invalid json".utf8)
    try! original.write(to: fileURL, options: .atomic)
    let store = HistoryStore(directoryURL: dir)
    let settings = makeSettings()

    #expect(store.entries.isEmpty)
    #expect(store.isUnavailable)

    #expect(store.purge(settings: settings) == .skipped)
    #expect(store.add(text: "new entry", settings: settings) == .skipped)
    #expect(!store.clear())
    store.deleteEntry(id: UUID())

    #expect(store.entries.isEmpty)
    #expect(!store.hasSaveFailure)
    #expect(try! Data(contentsOf: fileURL) == original)
  }

  @Test func initializingUnavailableHistoryRestoresRecording() {
    let dir = makeTempDirectory()
    let fileURL = dir.appendingPathComponent("history.json")
    try! Data("invalid json".utf8).write(to: fileURL, options: .atomic)
    let store = HistoryStore(directoryURL: dir)
    let settings = makeSettings()

    #expect(store.isUnavailable)
    #expect(store.initializeUnavailableHistory())
    #expect(!store.isUnavailable)
    #expect(store.entries.isEmpty)

    store.add(text: "recovered", settings: settings)
    let reloaded = HistoryStore(directoryURL: dir)
    #expect(!reloaded.isUnavailable)
    #expect(reloaded.entries.map(\.text) == ["recovered"])
  }

  @Test func failedInitializationKeepsHistoryUnavailable() {
    let dir = makeTempDirectory()
    let fileURL = dir.appendingPathComponent("history.json")
    try! FileManager.default.createDirectory(at: fileURL, withIntermediateDirectories: true)
    let store = HistoryStore(directoryURL: dir)

    #expect(store.isUnavailable)
    #expect(!store.initializeUnavailableHistory())
    #expect(store.isUnavailable)
    #expect(FileManager.default.fileExists(atPath: fileURL.path))
  }

  @Test func purgeCreatesHistoryFileInEmptyDirectory() throws {
    let dir = makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let suite = "test-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let store = HistoryStore(directoryURL: dir)
    #expect(store.entries.isEmpty)
    #expect(!store.isUnavailable)

    store.purge(settings: HistorySettings(defaults: defaults))

    let data = try Data(contentsOf: dir.appendingPathComponent("history.json"))
    #expect(try JSONDecoder().decode([HistoryEntry].self, from: data).isEmpty)
  }

  private func makeTestPasteboard() -> NSPasteboard {
    NSPasteboard(name: NSPasteboard.Name("com.ryotapoi.koecho.test.\(UUID().uuidString)"))
  }

  @Test func copyToClipboardSetsText() {
    let dir = makeTempDirectory()
    let store = HistoryStore(directoryURL: dir)
    let entry = HistoryEntry(text: "clipboard test")
    let pb = makeTestPasteboard()
    defer { pb.releaseGlobally() }
    #expect(store.copyToClipboard(entry: entry, using: pb))
    #expect(pb.string(forType: .string) == "clipboard test")
  }

  @Test func copyToClipboardReportsWriteFailure() {
    let store = HistoryStore(directoryURL: makeTempDirectory())
    let entry = HistoryEntry(text: "clipboard test")
    let pasteboard = makeTestPasteboard()
    defer { pasteboard.releaseGlobally() }
    let copied = store.copyToClipboard(entry: entry, using: pasteboard) { text, _ in
      #expect(text == entry.text)
      return false
    }
    #expect(!copied)
  }

  @Test func purgeKeepsOriginalFileWhenAllEntriesAreRetained() throws {
    let dir = makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let suite = "test-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = HistorySettings(defaults: defaults)
    let fileURL = dir.appendingPathComponent("history.json")
    let initialStore = HistoryStore(directoryURL: dir)
    initialStore.add(text: "keep", settings: settings)
    let original = Data(" \n\t".utf8) + (try Data(contentsOf: fileURL))
    try original.write(to: fileURL)
    let store = HistoryStore(directoryURL: dir)
    #expect(store.entries.map(\.text) == ["keep"])

    store.purge(settings: settings)

    #expect(store.entries.map(\.text) == ["keep"])
    #expect(try Data(contentsOf: fileURL) == original)
  }

  @Test func purgePersistsResult() {
    let dir = makeTempDirectory()
    let settings = makeSettings(historyMaxCount: 500)
    let store = HistoryStore(directoryURL: dir)
    store.add(text: "a", settings: settings)
    store.add(text: "b", settings: settings)
    store.add(text: "c", settings: settings)
    #expect(store.entries.count == 3)
    settings.historyMaxCount = 2
    store.purge(settings: settings)
    #expect(store.entries.count == 2)
    let reloaded = HistoryStore(directoryURL: dir)
    #expect(reloaded.entries.count == 2)
    #expect(reloaded.entries[0].text == "c")
    #expect(reloaded.entries[1].text == "b")
  }

  @Test func maxCountKeepsNewestOnAdd() {
    let dir = makeTempDirectory()
    let settings = makeSettings(historyMaxCount: 2)
    let store = HistoryStore(directoryURL: dir)
    store.add(text: "1", settings: settings)
    store.add(text: "2", settings: settings)
    store.add(text: "3", settings: settings)
    #expect(store.entries.count == 2)
    #expect(store.entries[0].text == "3")
    #expect(store.entries[1].text == "2")
    let reloaded = HistoryStore(directoryURL: dir)
    #expect(reloaded.entries.map(\.text) == ["3", "2"])
    #expect(reloaded.entries.map(\.id) == store.entries.map(\.id))
  }
}
