import AppKit
import Testing

@testable import Koecho
@testable import KoechoPlatform

private struct StubPasteEvents: CGEventClient {
  func isProcessTrusted() -> Bool { true }
  func simulatePaste() throws {}
}

private struct StubPasteTarget: ClipboardPasteTarget {
  let isTerminated = false
  let isFrontmost = true
  let localizedName: String? = "Test Target"

  func activate() {}
}

@MainActor
@Suite(.failOnUnexpectedAppInput)
struct AppTerminationTests {
  @Test func quitWithNothingToFinishTerminatesImmediately() {
    let reply = AppTermination().finishBeforeTerminating {
      Issue.record("Immediate termination must not be allowed a second time")
    }
    #expect(reply == .terminateNow)
  }

  @Test func quitWaitsForThePanelToFinish() async {
    var events: [String] = []
    let appTermination = AppTermination()
    appTermination.finishPanel = {
      await Task.yield()
      events.append("panel")
    }
    await withCheckedContinuation { continuation in
      let reply = appTermination.finishBeforeTerminating {
        events.append("terminate")
        continuation.resume()
      }
      #expect(reply == .terminateLater)
    }
    #expect(events == ["panel", "terminate"])
  }

  @Test(arguments: [false, true])
  func quitKeepsTheClipboardReadableUntilTermination(copiesAgain: Bool) async throws {
    let paster = ClipboardPaster(cgEventClient: StubPasteEvents())
    let appTermination = AppTermination(paster: paster)
    let pasteboard = NSPasteboard.withUniqueName()
    defer {
      paster.restoreClipboard()
      pasteboard.releaseGlobally()
    }
    pasteboard.clearContents()
    try #require(pasteboard.setString("original", forType: .string))
    let delay: Duration = .milliseconds(500)
    let sendStart = ContinuousClock.now
    try await paster.paste(text: "paste", to: StubPasteTarget(), using: pasteboard, pasteDelay: 0.5)

    var clipboardAtTermination: String?
    var terminationTime: ContinuousClock.Instant?
    let reply = appTermination.finishBeforeTerminating {
      clipboardAtTermination = pasteboard.string(forType: .string)
      terminationTime = .now
    }
    #expect(reply == .terminateLater)
    let repeatedReply = appTermination.finishBeforeTerminating {
      Issue.record("Repeated Quit must not allow termination twice")
    }
    #expect(repeatedReply == .terminateLater)
    try await Task.sleep(for: .milliseconds(50))
    #expect(terminationTime == nil)
    #expect(pasteboard.string(forType: .string) == "paste")
    if copiesAgain {
      pasteboard.clearContents()
      try #require(pasteboard.setString("new copy", forType: .string))
    }

    let deadline = ContinuousClock.now.advanced(by: .seconds(2))
    while terminationTime == nil, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    let time = try #require(terminationTime)
    #expect(sendStart.duration(to: time) >= delay)
    #expect(clipboardAtTermination == (copiesAgain ? "new copy" : "original"))
  }
}
