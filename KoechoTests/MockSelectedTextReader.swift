import AppKit
import KoechoPlatform

@testable import Koecho

@MainActor
final class MockSelectedTextReader: SelectedTextReading {
  var resultToReturn: SelectedTextResult?
  var onRead: (() -> Void)?
  private(set) var readPIDs: [pid_t] = []

  func read(from pid: pid_t) -> SelectedTextResult? {
    readPIDs.append(pid)
    onRead?()
    return resultToReturn
  }
}
