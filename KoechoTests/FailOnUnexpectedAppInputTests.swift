import AppKit
import Testing

@MainActor
struct FailOnUnexpectedAppInputTests {
  @Test
  func recordsUnexpectedKeyInput() async throws {
    try await expectInputIssue(for: .keyUp) {
      try #require(NSEvent.keyEvent(
        with: .keyUp, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
        context: nil, characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0
      ))
    }
  }

  @Test
  func recordsUnexpectedMouseInput() async throws {
    try await expectInputIssue(for: .leftMouseUp) {
      try #require(NSEvent.mouseEvent(
        with: .leftMouseUp, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
        context: nil, eventNumber: 0, clickCount: 1, pressure: 0
      ))
    }
  }

  @Test
  func recordsNoIssueWithoutInput() async throws {
    let test = try #require(Test.current)
    let testCase = try #require(Test.Case.current)
    let scope = try #require(FailOnUnexpectedAppInput.failOnUnexpectedAppInput.scopeProvider(for: test, testCase: testCase))
    try await scope.provideScope(for: test, testCase: testCase) {}
  }

  private func expectInputIssue(
    for type: NSEvent.EventType, makeEvent: @escaping @MainActor @Sendable () throws -> NSEvent
  ) async throws {
    let test = try #require(Test.current)
    let testCase = try #require(Test.Case.current)
    let scope = try #require(FailOnUnexpectedAppInput.failOnUnexpectedAppInput.scopeProvider(for: test, testCase: testCase))
    try await withKnownIssue {
      try await scope.provideScope(for: test, testCase: testCase) {
        try await MainActor.run {
          NSApp.sendEvent(try makeEvent())
        }
      }
    } matching: { issue in
      issue.comments.contains { $0.rawValue.hasPrefix("Unexpected app input (\(type)) for ") }
    }
  }
}
