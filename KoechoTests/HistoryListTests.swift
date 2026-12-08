import Foundation
import SwiftUI
import Testing

@testable import Koecho

@MainActor
struct HistoryListTests {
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
