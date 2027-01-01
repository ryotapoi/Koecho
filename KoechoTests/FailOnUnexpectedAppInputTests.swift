import AppKit
import Testing

@MainActor
struct FailOnUnexpectedAppInputTests {
  @Test
  func recordsUnexpectedKeyInput() async throws {
    try await expectInputIssue(for: .keyUp) {
      try #require(
        NSEvent.keyEvent(
          with: .keyUp, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
          context: nil, characters: "a", charactersIgnoringModifiers: "a", isARepeat: false,
          keyCode: 0
        ))
    }
  }

  @Test
  func recordsUnexpectedScrollInput() async throws {
    try await expectInputIssue(for: .scrollWheel) {
      let event = try #require(
        CGEvent(
          scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 1, wheel2: 0, wheel3: 0
        ))
      return try #require(NSEvent(cgEvent: event))
    }
  }

  @Test(arguments: [NSEvent.EventType.leftMouseUp, .leftMouseDragged])
  func recordsUnexpectedMouseButtonInput(type: NSEvent.EventType) async throws {
    try await expectInputIssue(for: type) {
      try Self.mouseEvent(type)
    }
  }

  @Test
  func recordsNoIssueForMouseMovement() async throws {
    try await withInputScope {
      try await MainActor.run {
        NSApp.sendEvent(try Self.mouseEvent(.mouseMoved))
      }
    }
  }

  @Test
  func recordsNoIssueWithoutInput() async throws {
    try await withInputScope {}
  }

  private func expectInputIssue(
    for type: NSEvent.EventType, makeEvent: @escaping @MainActor @Sendable () throws -> NSEvent
  ) async throws {
    try await withKnownIssue {
      try await withInputScope {
        try await MainActor.run {
          NSApp.sendEvent(try makeEvent())
        }
      }
    } matching: { issue in
      issue.comments.contains { $0.rawValue.hasPrefix("Unexpected app input (\(type)) for ") }
    }
  }

  private func withInputScope(_ function: @concurrent @Sendable () async throws -> Void)
    async throws
  {
    let test = try #require(Test.current)
    let testCase = try #require(Test.Case.current)
    let scope = try #require(
      FailOnUnexpectedAppInput.failOnUnexpectedAppInput.scopeProvider(for: test, testCase: testCase)
    )
    try await scope.provideScope(for: test, testCase: testCase, performing: function)
  }

  private static func mouseEvent(_ type: NSEvent.EventType) throws -> NSEvent {
    try #require(
      NSEvent.mouseEvent(
        with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
        context: nil, eventNumber: 0, clickCount: 1, pressure: 0
      ))
  }
}
