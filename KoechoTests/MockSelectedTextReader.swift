import AppKit
import KoechoPlatform

@testable import Koecho

@MainActor
final class MockSelectedTextReader: SelectedTextReading {
  var resultToReturn: SelectedTextResult?
  private(set) var readPIDs: [pid_t] = []

  func read(from pid: pid_t) -> SelectedTextResult? {
    readPIDs.append(pid)
    return resultToReturn
  }
}
