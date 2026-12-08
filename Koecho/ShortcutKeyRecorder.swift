import AppKit
import KoechoCore
import KoechoPlatform
import SwiftUI

nonisolated enum ShortcutKeyRecorderEventDecision: Equatable {
  case cancel
  case ignore
  case record(ShortcutKey)

  static func decide(
    keyCode: UInt16,
    characters: String?,
    modifiers: Set<Modifier>
  ) -> Self {
    guard keyCode != 53 else { return .cancel }
    guard let characters,
      let shortcut = ShortcutKey(modifiers: modifiers, character: characters)
    else {
      return .ignore
    }
    return .record(shortcut)
  }
}

struct ShortcutKeyRecorder: NSViewRepresentable {
  let label: LocalizedStringResource
  @Binding var shortcutKey: ShortcutKey?

  func makeNSView(context: Context) -> ShortcutKeyRecorderView {
    let view = ShortcutKeyRecorderView()
    updateNSView(view, context: context)
    return view
  }

  func updateNSView(_ nsView: ShortcutKeyRecorderView, context: Context) {
    nsView.label = String(localized: label)
    nsView.shortcutKey = shortcutKey
    nsView.onShortcutKeyChanged = { newValue in
      shortcutKey = newValue
    }
  }
}

final class ShortcutKeyRecorderView: NSView {
  var label = String(localized: "Shortcut Key") {
    didSet { updateAccessibilityLabels() }
  }
  var shortcutKey: ShortcutKey? {
    didSet { updateAppearance() }
  }
  var onShortcutKeyChanged: ((ShortcutKey?) -> Void)?

  private var isRecording = false
  private let recordButton = RecordButton()
  private let clearButton = ShortcutButton()

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    updateAppearance()
  }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    setup()
  }

  required init?(coder: NSCoder) {
    super.init(coder: coder)
    setup()
  }

  private func setup() {
    wantsLayer = true
    layer?.cornerRadius = 6
    layer?.borderWidth = 1

    recordButton.recorder = self
    recordButton.isBordered = false
    recordButton.alignment = .left
    recordButton.focusRingType = .exterior
    recordButton.target = self
    recordButton.action = #selector(startRecording)

    clearButton.bezelStyle = .inline
    clearButton.title = "\u{00D7}"  // ×
    clearButton.font = .systemFont(ofSize: 11)
    clearButton.isBordered = false
    clearButton.target = self
    clearButton.action = #selector(clearShortcut)

    for button in [recordButton, clearButton] {
      button.setAccessibilityElement(true)
      button.setAccessibilityRole(.button)
      button.translatesAutoresizingMaskIntoConstraints = false
      addSubview(button)
    }

    NSLayoutConstraint.activate([
      recordButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
      recordButton.trailingAnchor.constraint(equalTo: clearButton.leadingAnchor),
      recordButton.topAnchor.constraint(equalTo: topAnchor),
      recordButton.bottomAnchor.constraint(equalTo: bottomAnchor),
      clearButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
      clearButton.centerYAnchor.constraint(equalTo: centerYAnchor),
      clearButton.widthAnchor.constraint(equalToConstant: 16),
      clearButton.heightAnchor.constraint(equalToConstant: 16),
    ])

    updateAccessibilityLabels()
    updateAppearance()
  }

  override var intrinsicContentSize: NSSize {
    NSSize(width: 120, height: 22)
  }

  override func mouseDown(with event: NSEvent) {
    startRecording()
  }

  private func handleKeyEvent(_ event: NSEvent) -> Bool {
    guard isRecording else { return false }
    let decision = ShortcutKeyRecorderEventDecision.decide(
      keyCode: event.keyCode,
      characters: event.charactersIgnoringModifiers,
      modifiers: ShortcutKey.modifiers(from: event.modifierFlags)
    )

    switch decision {
    case .cancel:
      stopRecording()
    case .ignore:
      break
    case .record(let shortcut):
      shortcutKey = shortcut
      stopRecording()
      onShortcutKeyChanged?(shortcut)
    }
    return true
  }

  @objc private func startRecording() {
    guard !isRecording else { return }
    if let window, !window.makeFirstResponder(recordButton) { return }
    isRecording = true
    updateAppearance()
  }

  private func stopRecording() {
    guard isRecording else { return }
    isRecording = false
    updateAppearance()
  }

  @objc private func clearShortcut() {
    shortcutKey = nil
    onShortcutKeyChanged?(nil)
  }

  private func updateAccessibilityLabels() {
    recordButton.setAccessibilityLabel(
      String(
        localized: "Record shortcut for \(label)",
        comment: "Button to record the shortcut for the named setting.")
    )
    clearButton.setAccessibilityLabel(
      String(
        localized: "Clear shortcut for \(label)",
        comment: "Button to clear the shortcut for the named setting.")
    )
  }

  private func updateAppearance() {
    let text: String
    let color: NSColor
    if isRecording {
      text = String(localized: "Press shortcut...")
      color = .secondaryLabelColor
    } else if let shortcutKey {
      text = shortcutKey.displayName
      color = .labelColor
    } else {
      text = String(localized: "None")
      color = .tertiaryLabelColor
    }

    recordButton.attributedTitle = NSAttributedString(
      string: text,
      attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: color]
    )
    if recordButton.accessibilityValue() as? String != text {
      recordButton.setAccessibilityValue(text)
      NSAccessibility.post(element: recordButton, notification: .valueChanged)
    }
    clearButton.isHidden = shortcutKey == nil && !isRecording
    layer?.borderColor =
      isRecording
      ? NSColor.controlAccentColor.cgColor
      : NSColor.separatorColor.cgColor
    layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
  }

  private class ShortcutButton: NSButton {
    override func accessibilityPerformPress() -> Bool {
      guard isEnabled else { return false }
      performClick(nil)
      return true
    }
  }

  private final class RecordButton: ShortcutButton {
    weak var recorder: ShortcutKeyRecorderView?

    // Capture combinations before other controls handle their key equivalents.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      if recorder?.handleKeyEvent(event) == true { return true }
      return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
      if recorder?.handleKeyEvent(event) == true { return }
      let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
      if event.charactersIgnoringModifiers == " ", modifiers.isEmpty {
        if !event.isARepeat { performClick(nil) }
      } else {
        super.keyDown(with: event)
      }
    }

    override func resignFirstResponder() -> Bool {
      recorder?.stopRecording()
      return super.resignFirstResponder()
    }
  }
}
