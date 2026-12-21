import AppKit
import Foundation
import KoechoCore
import Testing

@testable import Koecho

@MainActor
@Suite(.failOnUnexpectedAppInput)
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

  @Test func mouseRecordingKeepsClearVisibleUntilRecordingEnds() throws {
    let view = ShortcutKeyRecorderView()
    let recordButton = try recordButton(in: view)
    let clearButton = try clearButton(in: view)
    let shortcut = ShortcutKey(modifiers: [.command], character: "r")!
    var changes: [ShortcutKey?] = []
    view.onShortcutKeyChanged = { changes.append($0) }
    let click = try #require(
      NSEvent.mouseEvent(
        with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
      ))

    view.mouseDown(with: click)
    #expect(!clearButton.isHidden)
    view.shortcutKey = shortcut
    view.shortcutKey = nil
    #expect(!clearButton.isHidden)

    #expect(recordButton.performKeyEquivalent(with: try keyEvent("\u{1B}", code: 53)))
    #expect(clearButton.isHidden)
    #expect(changes.isEmpty)

    view.mouseDown(with: click)
    #expect(
      recordButton.performKeyEquivalent(with: try keyEvent("r", code: 15, modifiers: .command)))
    #expect(view.shortcutKey == shortcut)
    #expect(!clearButton.isHidden)
    #expect(changes == [shortcut])
  }

  @Test func focusedSpaceStartsRecordingAndNextShortcutUpdatesOnlyThatRecorder() throws {
    let view = ShortcutKeyRecorderView()
    let otherView = ShortcutKeyRecorderView()
    let window = window(containing: view, otherView)
    let button = try recordButton(in: view)
    let clear = try clearButton(in: view)
    let shortcut = ShortcutKey(modifiers: [.command], character: "r")!
    var changes: [ShortcutKey?] = []
    var otherChanges: [ShortcutKey?] = []
    view.onShortcutKeyChanged = { changes.append($0) }
    otherView.onShortcutKeyChanged = { otherChanges.append($0) }

    #expect(window.makeFirstResponder(button))
    #expect(window.firstResponder === button)
    window.sendEvent(try keyEvent(" ", code: 49, windowNumber: window.windowNumber))
    #expect(!clear.isHidden)
    #expect(changes.isEmpty)

    let commandR = try keyEvent(
      "r", code: 15, modifiers: .command, windowNumber: window.windowNumber)
    #expect(!otherView.performKeyEquivalent(with: commandR))
    #expect(window.contentView?.performKeyEquivalent(with: commandR) == true)
    #expect(view.shortcutKey == shortcut)
    #expect(changes == [shortcut])
    #expect(otherView.shortcutKey == nil)
    #expect(otherChanges.isEmpty)
    #expect(window.contentView?.performKeyEquivalent(with: commandR) == false)
  }

  @Test func accessibilityExposesIndependentRecordAndClearActions() throws {
    let view = ShortcutKeyRecorderView()
    let window = window(containing: view)
    let original = ShortcutKey(modifiers: [.control], character: "s")!
    let shortcut = ShortcutKey(modifiers: [.command], character: "r")!
    view.label = "Example setting"
    view.shortcutKey = original
    var changes: [ShortcutKey?] = []
    view.onShortcutKeyChanged = { changes.append($0) }

    let buttons = view.accessibilityChildren()?.compactMap { $0 as? NSButton } ?? []
    let record = try #require(buttons.first { $0.title == original.displayName })
    let clear = try #require(buttons.first { $0.title == "×" })
    #expect(record.accessibilityRole() == .button)
    #expect(clear.accessibilityRole() == .button)
    #expect(record.accessibilityLabel()?.contains(view.label) == true)
    #expect(clear.accessibilityLabel()?.contains(view.label) == true)
    #expect(record.accessibilityLabel() != clear.accessibilityLabel())
    #expect(record.accessibilityValue() as? String == original.displayName)

    #expect(record.accessibilityPerformPress())
    #expect(window.firstResponder === record)
    #expect(record.accessibilityValue() as? String == record.title)
    #expect(record.title != original.displayName)
    #expect(changes.isEmpty)
    window.sendEvent(
      try keyEvent("r", code: 15, modifiers: .command, windowNumber: window.windowNumber))
    #expect(record.accessibilityValue() as? String == shortcut.displayName)
    #expect(view.shortcutKey == shortcut)
    #expect(changes == [shortcut])

    #expect(clear.accessibilityPerformPress())
    #expect(view.shortcutKey == nil)
    #expect(changes == [shortcut, nil])
  }

  @Test func leavingRecordButtonCancelsAndPreservesCurrentAssignment() throws {
    let view = ShortcutKeyRecorderView()
    let otherView = ShortcutKeyRecorderView()
    let window = window(containing: view, otherView)
    let button = try recordButton(in: view)
    let oldShortcut = ShortcutKey(modifiers: [.control], character: "s")!
    view.shortcutKey = oldShortcut
    var changes: [ShortcutKey?] = []
    view.onShortcutKeyChanged = { changes.append($0) }

    #expect(button.accessibilityPerformPress())
    #expect(window.firstResponder === button)
    #expect(window.makeFirstResponder(try recordButton(in: otherView)))
    #expect(!button.performKeyEquivalent(with: try keyEvent("r", code: 15, modifiers: .command)))
    #expect(view.shortcutKey == oldShortcut)
    #expect(changes.isEmpty)
  }

  @Test func completeJapanesePromptFitsBeforeClearButton() throws {
    let view = ShortcutKeyRecorderView(frame: NSRect(x: 0, y: 0, width: 120, height: 22))
    let record = try recordButton(in: view)
    let clear = try clearButton(in: view)
    let path = try #require(Bundle.main.path(forResource: "ja", ofType: "lproj"))
    let japanese = try #require(Bundle(path: path))
    let localizedPrompt = japanese.localizedString(
      forKey: "Press shortcut...", value: nil, table: nil)

    #expect(record.accessibilityPerformPress())
    #expect(!clear.isHidden)
    view.layoutSubtreeIfNeeded()
    let cell = try #require(record.cell as? NSButtonCell)
    let titleBounds = cell.titleRect(forBounds: record.bounds)
    let titleAttributes = record.attributedTitle.attributes(at: 0, effectiveRange: nil)
    let promptSize = NSAttributedString(string: localizedPrompt, attributes: titleAttributes).size()

    #expect(localizedPrompt != "Press shortcut...")
    #expect(promptSize.width <= titleBounds.width)
    #expect(promptSize.height <= record.bounds.height)
    #expect(record.frame.maxX <= clear.frame.minX)
  }

  private func recordButton(in view: ShortcutKeyRecorderView) throws -> NSButton {
    try #require(view.subviews.compactMap { $0 as? NSButton }.first { $0.title != "×" })
  }

  private func clearButton(in view: ShortcutKeyRecorderView) throws -> NSButton {
    try #require(view.subviews.compactMap { $0 as? NSButton }.first { $0.title == "×" })
  }

  private func window(containing views: ShortcutKeyRecorderView...) -> NSWindow {
    let window = TestWindow(
      contentRect: NSRect(x: 0, y: 0, width: 120, height: 22 * views.count),
      styleMask: [.titled], backing: .buffered, defer: true
    )
    for (index, view) in views.enumerated() {
      view.frame = NSRect(x: 0, y: 22 * index, width: 120, height: 22)
      window.contentView?.addSubview(view)
    }
    return window
  }

  private func keyEvent(
    _ characters: String, code: UInt16, modifiers: NSEvent.ModifierFlags = [], windowNumber: Int = 0
  ) throws -> NSEvent {
    try #require(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
        windowNumber: windowNumber, context: nil, characters: characters,
        charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
      ))
  }
}
