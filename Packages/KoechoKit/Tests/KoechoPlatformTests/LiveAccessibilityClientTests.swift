import ApplicationServices
import Foundation
import Testing

@testable import KoechoPlatform

@MainActor
struct LiveAccessibilityClientTests {
  enum SelectionResponse: CaseIterable {
    case available
    case focusTimedOut
    case selectionTimedOut
    case couldNotSetFocusTimeout
    case couldNotSetSelectionTimeout
  }

  @Test(arguments: SelectionResponse.allCases)
  func selectedTextUsesADeadlineOnBothAXElements(response: SelectionResponse) {
    let stub = SelectionAXStub(response: response)
    let liveClient = LiveAccessibilityClient(
      setMessagingTimeout: stub.setTimeout,
      copyAttributeValue: stub.copyAttribute
    )
    let reader = SelectedTextReader(accessibilityClient: TrustedSelectionClient(live: liveClient))

    let selection = reader.read(from: stub.openingPID)

    switch response {
    case .available:
      #expect(selection?.text == "opening selection")
      #expect(stub.reads == ["focused", "selected"])
      #expect(stub.timeoutCount == 2)
    case .focusTimedOut:
      #expect(selection == nil)
      #expect(stub.reads == ["focused"])
      #expect(stub.timeoutCount == 1)
    case .selectionTimedOut:
      #expect(selection == nil)
      #expect(stub.reads == ["focused", "selected"])
      #expect(stub.timeoutCount == 2)
    case .couldNotSetFocusTimeout:
      #expect(selection == nil)
      #expect(stub.reads.isEmpty)
      #expect(stub.timeoutCount == 1)
    case .couldNotSetSelectionTimeout:
      #expect(selection == nil)
      #expect(stub.reads == ["focused"])
      #expect(stub.timeoutCount == 2)
    }
  }
}

private final class SelectionAXStub: @unchecked Sendable {
  let openingPID: pid_t = 100_001
  private let focusedElement = AXUIElementCreateApplication(100_002)
  private let response: LiveAccessibilityClientTests.SelectionResponse
  private var timedElement: AXUIElement?
  private(set) var timeoutCount = 0
  private(set) var reads: [String] = []

  init(response: LiveAccessibilityClientTests.SelectionResponse) {
    self.response = response
  }

  func setTimeout(_ element: AXUIElement, _ seconds: Float) -> AXError {
    MainActor.preconditionIsolated()
    timeoutCount += 1
    #expect(seconds == 0.05)
    if element === focusedElement {
      if response == .couldNotSetSelectionTimeout { return .failure }
    } else {
      var pid: pid_t = 0
      #expect(AXUIElementGetPid(element, &pid) == .success)
      #expect(pid == openingPID)
      if response == .couldNotSetFocusTimeout { return .failure }
    }
    timedElement = element
    return .success
  }

  func copyAttribute(
    _ element: AXUIElement, _ attribute: CFString, _ output: UnsafeMutablePointer<CFTypeRef?>
  ) -> AXError {
    MainActor.preconditionIsolated()
    #expect(timedElement === element)
    timedElement = nil
    if element === focusedElement {
      #expect(attribute as String == kAXSelectedTextAttribute as String)
      reads.append("selected")
      output.pointee = "opening selection" as CFString
      return response == .selectionTimedOut ? .cannotComplete : .success
    }

    #expect(attribute as String == kAXFocusedUIElementAttribute as String)
    reads.append("focused")
    output.pointee = focusedElement
    return response == .focusTimedOut ? .cannotComplete : .success
  }
}

private struct TrustedSelectionClient: AccessibilityClient {
  let live: LiveAccessibilityClient

  func isProcessTrusted() -> Bool { true }
  func focusedUIElement(for pid: pid_t) -> AXUIElement? { live.focusedUIElement(for: pid) }
  func selectedText(of element: AXUIElement) -> String? { live.selectedText(of: element) }
}
