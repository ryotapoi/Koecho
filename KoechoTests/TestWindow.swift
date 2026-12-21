import AppKit
import Testing

@testable import Koecho

@MainActor
class TestWindow: NSWindow {
  override init(
    contentRect: NSRect, styleMask: NSWindow.StyleMask,
    backing: NSWindow.BackingStoreType, defer flag: Bool
  ) {
    super.init(contentRect: contentRect, styleMask: styleMask, backing: backing, defer: flag)
    configureForHostedTest()
  }

  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
}

@MainActor
final class TestInputPanel: InputPanel {
  override init(contentRect: NSRect) {
    super.init(contentRect: contentRect)
    configureForHostedTest()
  }

  override var canBecomeKey: Bool { false }
  override var isKeyWindow: Bool { isVisible }

  override func makeKeyAndOrderFront(_ sender: Any?) {
    orderFront(sender)
  }
}

private extension NSWindow {
  func configureForHostedTest() {
    alphaValue = 0
    ignoresMouseEvents = true
  }
}

@MainActor
func expectVisibleWithoutTakingFocus(
  _ window: NSWindow, sourceLocation: SourceLocation = #_sourceLocation
) {
  #expect(window.isVisible, sourceLocation: sourceLocation)
  #expect(window.alphaValue == 0, sourceLocation: sourceLocation)
  #expect(window.ignoresMouseEvents, sourceLocation: sourceLocation)
  #expect(!window.canBecomeKey, sourceLocation: sourceLocation)
  #expect(NSApp.keyWindow !== window, sourceLocation: sourceLocation)
}
