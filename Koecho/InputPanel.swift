import AppKit
import KoechoCore
import KoechoPlatform

final class InputPanel: NSPanel {
  var onEscape: (() -> Void)?
  var onShortcutKey: ((ShortcutKey) -> Bool)?

  init(contentRect: NSRect) {
    super.init(
      contentRect: contentRect,
      styleMask: [.nonactivatingPanel, .titled, .closable, .resizable, .fullSizeContentView],
      backing: .buffered,
      defer: false
    )

    level = .floating
    hidesOnDeactivate = false
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    titlebarAppearsTransparent = true
    titleVisibility = .hidden
    titlebarSeparatorStyle = .none
    isMovableByWindowBackground = true
    isReleasedWhenClosed = false
    minSize = NSSize(width: 320, height: 180)
  }

  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }

  override func close() {
    onEscape?()
  }

  override func cancelOperation(_ sender: Any?) {
    onEscape?()
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    guard let characters = event.charactersIgnoringModifiers,
      let shortcut = ShortcutKey(
        modifiers: ShortcutKey.modifiers(from: event.modifierFlags), character: characters)
    else {
      return super.performKeyEquivalent(with: event)
    }

    if onShortcutKey?(shortcut) == true { return true }
    return super.performKeyEquivalent(with: event)
  }
}
