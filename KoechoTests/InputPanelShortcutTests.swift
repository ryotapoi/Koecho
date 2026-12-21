import AppKit
import Foundation
import KoechoCore
import Testing

@testable import Koecho

@MainActor
@Suite(.failOnUnexpectedAppInput)
struct InputPanelShortcutTests {
  @Test func keyEquivalentMatchesShortcutDecodedFromUppercaseJSON() throws {
    let saved = Data(#"{"modifiers":["command","shift"],"character":"R"}"#.utf8)
    let shortcut = try JSONDecoder().decode(ShortcutKey.self, from: saved)
    let panel = TestInputPanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 180))
    var received: ShortcutKey?
    panel.onShortcutKey = {
      received = $0
      return $0 == shortcut
    }
    let event = try #require(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [.command, .shift], timestamp: 0,
        windowNumber: panel.windowNumber, context: nil, characters: "R",
        charactersIgnoringModifiers: "R", isARepeat: false, keyCode: 15
      ))

    #expect(panel.performKeyEquivalent(with: event))
    #expect(received == shortcut)
  }
}
