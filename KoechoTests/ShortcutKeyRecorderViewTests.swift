import AppKit
import KoechoCore
import Testing

@testable import Koecho

@MainActor
struct ShortcutKeyRecorderViewTests {
  @Test func initialAssignmentCanBeClearedWithoutRecording() throws {
    let view = ShortcutKeyRecorderView()
    let clearButton = try clearButton(in: view)
    var changes: [ShortcutKey?] = []
    view.onShortcutKeyChanged = { changes.append($0) }

    view.shortcutKey = ShortcutKey(modifiers: [.command], character: "r")!

    #expect(!clearButton.isHidden)
    clearButton.performClick(nil)

    #expect(view.shortcutKey == nil)
    #expect(clearButton.isHidden)
    #expect(changes == [nil])
  }

  @Test func externalAssignmentsUpdateVisibilityWithoutNotifying() throws {
    let view = ShortcutKeyRecorderView()
    let clearButton = try clearButton(in: view)
    var changes: [ShortcutKey?] = []
    view.onShortcutKeyChanged = { changes.append($0) }

    #expect(clearButton.isHidden)
    view.shortcutKey = ShortcutKey(modifiers: [.command], character: "r")!
    #expect(!clearButton.isHidden)
    view.shortcutKey = nil
    #expect(clearButton.isHidden)
    #expect(changes.isEmpty)
  }

  @Test func recordingKeepsClearVisibleUntilRecordingEnds() throws {
    let view = ShortcutKeyRecorderView()
    let clearButton = try clearButton(in: view)
    let shortcut = ShortcutKey(modifiers: [.command], character: "r")!
    var changes: [ShortcutKey?] = []
    view.onShortcutKeyChanged = { changes.append($0) }
    let click = try #require(
      NSEvent.mouseEvent(
        with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
      ))
    let escape = try #require(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: 0, context: nil, characters: "\u{1B}",
        charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53
      ))
    let commandR = try #require(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 0,
        windowNumber: 0, context: nil, characters: "r",
        charactersIgnoringModifiers: "r", isARepeat: false, keyCode: 15
      ))

    view.mouseDown(with: click)
    #expect(!clearButton.isHidden)
    view.shortcutKey = shortcut
    view.shortcutKey = nil
    #expect(!clearButton.isHidden)

    #expect(view.performKeyEquivalent(with: escape))
    #expect(clearButton.isHidden)
    #expect(changes.isEmpty)

    view.mouseDown(with: click)
    #expect(view.performKeyEquivalent(with: commandR))
    #expect(view.shortcutKey == shortcut)
    #expect(!clearButton.isHidden)
    #expect(changes == [shortcut])
  }

  private func clearButton(in view: ShortcutKeyRecorderView) throws -> NSButton {
    try #require(view.subviews.compactMap { $0 as? NSButton }.first { $0.title == "×" })
  }
}
