import ApplicationServices
import KoechoCore

public protocol AccessibilityClient: Sendable {
  func isProcessTrusted() -> Bool
  func focusedUIElement(for pid: pid_t) -> AXUIElement?
  func selectedText(of element: AXUIElement) -> String?
}

public nonisolated struct LiveAccessibilityClient: AccessibilityClient {
  private static let selectionMessageTimeout: Float = 0.05

  typealias SetMessagingTimeout = @Sendable (AXUIElement, Float) -> AXError
  typealias CopyAttributeValue = @Sendable (
    AXUIElement, CFString, UnsafeMutablePointer<CFTypeRef?>
  ) -> AXError

  private let setMessagingTimeout: SetMessagingTimeout
  private let copyAttributeValue: CopyAttributeValue

  public init() {
    self.init(
      setMessagingTimeout: AXUIElementSetMessagingTimeout,
      copyAttributeValue: AXUIElementCopyAttributeValue
    )
  }

  init(
    setMessagingTimeout: @escaping SetMessagingTimeout,
    copyAttributeValue: @escaping CopyAttributeValue
  ) {
    self.setMessagingTimeout = setMessagingTimeout
    self.copyAttributeValue = copyAttributeValue
  }

  public func isProcessTrusted() -> Bool {
    checkAccessibilityTrust()
  }

  public func focusedUIElement(for pid: pid_t) -> AXUIElement? {
    let appElement = AXUIElementCreateApplication(pid)
    guard let focusedElement = selectionAttribute(
      kAXFocusedUIElementAttribute as CFString, of: appElement
    ), CFGetTypeID(focusedElement) == AXUIElementGetTypeID() else {
      return nil
    }
    return (focusedElement as! AXUIElement)
  }

  public func selectedText(of element: AXUIElement) -> String? {
    guard let text = selectionAttribute(kAXSelectedTextAttribute as CFString, of: element)
      as? String, !text.isEmpty
    else {
      return nil
    }
    return text
  }

  private func selectionAttribute(_ attribute: CFString, of element: AXUIElement) -> CFTypeRef? {
    guard setMessagingTimeout(element, Self.selectionMessageTimeout) == .success else {
      return nil
    }

    var value: CFTypeRef?
    guard copyAttributeValue(element, attribute, &value) == .success else { return nil }
    return value
  }
}
