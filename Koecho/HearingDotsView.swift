import AppKit

final class HearingDotsView: NSView {
  private static let diameterPerFontSize: CGFloat = 0.13
  private static let spacingPerFontSize: CGFloat = 0.15
  private static let capsulePaddingPerFontSize = NSSize(width: 0.15, height: 0.1)
  private static let overlapWithTextPerFontSize: CGFloat = 0.13
  private static let capsuleContrast: CGFloat = 0.15
  private static let capsuleAlpha: CGFloat = 0.9
  private static let borderWidth: CGFloat = 0.5
  private static let faintOpacity: Float = 0.22
  private static let steadyOpacity: Float = 0.5
  private static let strongOpacity: Float = 0.75
  private static let cycleSeconds = 1.1
  private static let fadeSeconds = 0.1
  private static let dotCount = 3

  private var fontSize = NSFont.systemFontSize

  static func size(fontSize: CGFloat) -> NSSize {
    let count = CGFloat(dotCount)
    let padding = capsulePaddingPerFontSize
    return NSSize(
      width: fontSize * (diameterPerFontSize * count + spacingPerFontSize * (count - 1) + padding.width * 2),
      height: fontSize * (diameterPerFontSize + padding.height * 2))
  }

  static func overlapWithText(fontSize: CGFloat) -> CGFloat { fontSize * overlapWithTextPerFontSize }

  func frame(nextTo caret: NSRect, fontSize: CGFloat, isBelow: Bool) -> NSRect {
    let size = Self.size(fontSize: fontSize)
    let overlap = Self.overlapWithText(fontSize: fontSize)
    let y = isBelow ? caret.maxY - overlap : caret.minY + overlap - size.height
    return NSRect(origin: NSPoint(x: caret.minX, y: y), size: size)
  }

  func place(at frame: NSRect, fontSize: CGFloat) {
    self.fontSize = fontSize
    self.frame = frame
    layOutDots()
  }

  override func layout() {
    super.layout()
    layOutDots()
  }

  private let dots = (0..<dotCount).map { _ in CALayer() }
  private(set) var isShowing = false

  init() {
    super.init(frame: .zero)
    wantsLayer = true
    alphaValue = 0
    layer?.borderWidth = Self.borderWidth
    for dot in dots {
      dot.opacity = Self.steadyOpacity
      layer?.addSublayer(dot)
    }
    setAccessibilityElement(false)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  override var wantsUpdateLayer: Bool { true }

  override func updateLayer() {
    layer?.backgroundColor = Self.capsuleColor?.cgColor
    layer?.borderColor = NSColor.separatorColor.cgColor
    for dot in dots { dot.backgroundColor = NSColor.labelColor.cgColor }
  }

  private static var capsuleColor: NSColor? {
    NSColor.textBackgroundColor.usingColorSpace(.sRGB)?
      .blended(withFraction: capsuleContrast, of: NSColor.labelColor)?.withAlphaComponent(capsuleAlpha)
  }

  private func layOutDots() {
    let diameter = fontSize * Self.diameterPerFontSize
    let step = diameter + fontSize * Self.spacingPerFontSize
    let padding = Self.capsulePaddingPerFontSize
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer?.cornerRadius = bounds.height / 2
    for (index, dot) in dots.enumerated() {
      dot.frame = NSRect(
        x: fontSize * padding.width + CGFloat(index) * step, y: fontSize * padding.height,
        width: diameter, height: diameter)
      dot.cornerRadius = diameter / 2
    }
    CATransaction.commit()
  }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  func show() {
    guard !isShowing else { return }
    isShowing = true
    if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
      stopPulsing()
    } else {
      startPulsing()
    }
    fade(to: 1)
  }

  func hide() {
    guard isShowing else { return }
    isShowing = false
    fade(to: 0)
  }

  private func fade(to alpha: CGFloat) {
    NSAnimationContext.runAnimationGroup { context in
      context.duration = Self.fadeSeconds
      animator().alphaValue = alpha
    } completionHandler: { [weak self] in
      MainActor.assumeIsolated {
        guard let self, !self.isShowing else { return }
        self.stopPulsing()
      }
    }
  }

  private func startPulsing() {
    for (index, dot) in dots.enumerated() {
      let pulse = CAKeyframeAnimation(keyPath: "opacity")
      pulse.values = [Self.faintOpacity, Self.strongOpacity, Self.faintOpacity, Self.faintOpacity]
      pulse.keyTimes = [0, 0.3, 0.6, 1]
      pulse.duration = Self.cycleSeconds
      pulse.timeOffset = Self.cycleSeconds * (1 - Double(index) / Double(Self.dotCount * 2))
      pulse.repeatCount = .infinity
      dot.add(pulse, forKey: "pulse")
    }
  }

  private func stopPulsing() {
    for dot in dots { dot.removeAnimation(forKey: "pulse") }
  }
}
