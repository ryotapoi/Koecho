import Foundation
import KoechoCore
import KoechoPlatform
import SwiftUI
import Testing

@testable import Koecho

@MainActor
@Suite(.failOnUnexpectedAppInput)
struct HistoryListTests {
  @Test(arguments: [false, true])
  func historyWarningAppearsEvenWhenEmptyAndClearsAfterSaving(purgeAtLaunch: Bool) throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("koecho-test-\(UUID())")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let suite = "test-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = HistorySettings(defaults: defaults)
    settings.isHistoryEnabled = true
    let store = HistoryStore(directoryURL: dir)
    let view = HistoryView(historyStore: store, historySettings: settings)
    let blocker = dir.appendingPathComponent("history.json")
    try FileManager.default.createDirectory(at: blocker, withIntermediateDirectories: false)

    #expect(view.saveWarning == nil)
    if purgeAtLaunch {
      store.purge(settings: settings)
    } else {
      store.add(text: "unsaved", settings: settings)
    }
    #expect(store.entries.isEmpty)
    let warning = try #require(view.saveWarning)
    #expect(String(localized: warning) == String(localized: "History Has Not Been Saved"))

    try FileManager.default.removeItem(at: blocker)
    #expect(store.clear())
    #expect(view.saveWarning == nil)
  }

  @Test func dismissingPreviousFullTextKeepsNewSelection() {
    let firstID = UUID()
    let secondID = UUID()
    var selectedID: UUID? = firstID
    let list = HistoryList(
      entries: [],
      copiedEntryID: nil,
      popoverEntryID: Binding(get: { selectedID }, set: { selectedID = $0 }),
      onCopy: { _ in }
    )
    let first = list.fullTextPresentation(for: firstID)
    let second = list.fullTextPresentation(for: secondID)

    #expect(first.wrappedValue)
    #expect(!second.wrappedValue)
    second.wrappedValue = true
    #expect(selectedID == firstID)

    selectedID = secondID
    first.wrappedValue = false

    #expect(!first.wrappedValue)
    #expect(second.wrappedValue)
    #expect(selectedID == secondID)

    second.wrappedValue = false

    #expect(!second.wrappedValue)
    #expect(selectedID == nil)
  }
}
