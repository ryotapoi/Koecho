import AppKit
import Testing

extension Trait where Self == FailOnUnexpectedAppInput {
  static var failOnUnexpectedAppInput: Self { Self() }
}

struct FailOnUnexpectedAppInput: SuiteTrait, TestTrait, TestScoping {
  var isRecursive: Bool { true }

  func scopeProvider(for test: Test, testCase: Test.Case?) -> Self? {
    testCase == nil ? nil : self
  }

  @MainActor
  func provideScope(
    for test: Test, testCase: Test.Case?, performing function: @concurrent @Sendable () async throws -> Void
  ) async throws {
    await HostedTestExecution.acquire()
    defer { HostedTestExecution.release() }

    var events: [Comment] = []
    let monitor = NSEvent.addLocalMonitorForEvents(
      matching: [
        .keyDown, .keyUp, .flagsChanged,
        .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp,
        .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .mouseMoved, .scrollWheel,
      ]
    ) { event in
      let windowDescription: String
      if let window = event.window {
        windowDescription = "\(type(of: window)) window #\(window.windowNumber)"
      } else if event.windowNumber > 0 {
        windowDescription = "window #\(event.windowNumber)"
      } else {
        windowDescription = "unknown window"
      }
      events.append("Unexpected app input (\(event.type)) for \(windowDescription)")
      return event
    }
    defer {
      if let monitor {
        NSEvent.removeMonitor(monitor)
      }
      for event in events {
        Issue.record(event, sourceLocation: test.sourceLocation)
      }
    }

    if monitor == nil {
      Issue.record("Could not monitor app input", sourceLocation: test.sourceLocation)
    }
    try await function()
  }
}

@MainActor
private enum HostedTestExecution {
  private static var occupied = false
  private static var waiters: [CheckedContinuation<Void, Never>] = []

  static func acquire() async {
    if occupied {
      await withCheckedContinuation { waiters.append($0) }
    } else {
      occupied = true
    }
  }

  static func release() {
    if waiters.isEmpty {
      occupied = false
    } else {
      waiters.removeFirst().resume()
    }
  }
}
