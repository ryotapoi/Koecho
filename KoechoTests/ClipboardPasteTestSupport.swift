import AppKit
import Foundation

@testable import Koecho
@testable import KoechoPlatform

final class InMemoryPasteboard: ClipboardPasteboard {
  let name = NSPasteboard.Name("InputPanelConfirmation")
  private(set) var changeCount = 0
  private var contents: [PasteboardItem]

  var text: String? {
    contents.first?.dataByType[.string].flatMap { String(data: $0, encoding: .utf8) }
  }

  init(text: String) {
    contents = Self.items(for: text)
  }

  func snapshot() -> [PasteboardItem] { contents }

  func clearContents() -> Int {
    changeCount += 1
    contents = []
    return changeCount
  }

  func writeText(_ text: String) -> Bool {
    contents = Self.items(for: text)
    return true
  }

  func restore(_ contents: [PasteboardItem]) -> Bool {
    _ = clearContents()
    self.contents = contents
    return true
  }

  private static func items(for text: String) -> [PasteboardItem] {
    [PasteboardItem(types: [.string], dataByType: [.string: Data(text.utf8)])]
  }
}

private struct ForegroundPasteTarget: ClipboardPasteTarget {
  let application: NSRunningApplication
  let foreground: MockForegroundApplications

  var isTerminated: Bool { false }
  var isFrontmost: Bool { foreground.frontmostApplication === application }
  var localizedName: String? { nil }

  func activate() { foreground.activate(application) }
}

private nonisolated struct ObservedPasteEvents: CGEventClient {
  let onPaste: @MainActor @Sendable () -> Void

  func isProcessTrusted() -> Bool { true }
  func simulatePaste() throws { MainActor.assumeIsolated(onPaste) }
}

@MainActor
final class ClipboardPasteTestSupport {
  struct Delivery: Equatable {
    let applicationPID: pid_t?
    let text: String?
  }

  let pasteboard: InMemoryPasteboard
  let foreground = MockForegroundApplications()
  private(set) var deliveries: [Delivery] = []

  init(original: String) {
    pasteboard = InMemoryPasteboard(text: original)
  }

  lazy var paster = ClipboardPaster(
    cgEventClient: ObservedPasteEvents { [weak self] in
      guard let self else { return }
      deliveries.append(.init(
        applicationPID: foreground.frontmostApplication?.processIdentifier,
        text: pasteboard.text))
    },
    readPasteboard: { [pasteboard] in pasteboard },
    makeTarget: { [foreground] in ForegroundPasteTarget(application: $0, foreground: foreground) }
  )
}
