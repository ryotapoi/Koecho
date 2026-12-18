import AppKit
import Foundation
import KoechoCore
import Testing

@testable import KoechoPlatform

private final class MockCGEventClient: CGEventClient, @unchecked Sendable {
  var trusted = true
  var simulatePasteCallCount = 0
  var simulatePasteError: (any Error)?

  func isProcessTrusted() -> Bool { trusted }

  func simulatePaste() throws {
    simulatePasteCallCount += 1
    if let error = simulatePasteError {
      throw error
    }
  }
}

private final class MockClipboardPasteTarget: ClipboardPasteTarget {
  var isTerminated = false
  var isFrontmost = false
  var acceptsActivation = true
  var localizedName: String? = "Test Target"
  var activateCallCount = 0

  func activate() {
    activateCallCount += 1
    if acceptsActivation { isFrontmost = true }
  }
}

private final class FakeClipboardPasteboard: ClipboardPasteboard {
  let name: NSPasteboard.Name
  private(set) var changeCount = 0
  private var contents: [PasteboardItem] = []
  var writeFailure: ((String) -> Void)?

  var text: String? {
    contents.first?.dataByType[.string].flatMap { String(data: $0, encoding: .utf8) }
  }

  init(name: String, text: String) {
    self.name = NSPasteboard.Name(name)
    copy(text)
  }

  func snapshot() -> [PasteboardItem] { contents }

  func clearContents() -> Int {
    changeCount += 1
    contents = []
    return changeCount
  }

  func writeText(_ text: String) -> Bool {
    if let writeFailure {
      writeFailure(text)
      return false
    }
    contents = textContents(text)
    return true
  }

  func restore(_ contents: [PasteboardItem]) -> Bool {
    _ = clearContents()
    self.contents = contents
    return true
  }

  func copy(_ text: String) {
    _ = restore(textContents(text))
  }

  private func textContents(_ text: String) -> [PasteboardItem] {
    [PasteboardItem(types: [.string], dataByType: [.string: Data(text.utf8)])]
  }
}

@MainActor
struct ClipboardPasterTests {
  private func makeTestPasteboard() -> NSPasteboard {
    NSPasteboard(name: NSPasteboard.Name("com.ryotapoi.koecho.test.\(UUID().uuidString)"))
  }

  private func waitForString(_ expected: String, on pasteboard: NSPasteboard) async -> Bool {
    let deadline = ContinuousClock.now.advanced(by: .seconds(2))
    while ContinuousClock.now < deadline {
      if pasteboard.string(forType: .string) == expected { return true }
      try? await Task.sleep(for: .milliseconds(20))
    }
    return pasteboard.string(forType: .string) == expected
  }

  @Test(arguments: [false, true], [false, true])
  func failedWriteSkipsPasteAndRestoresOnlyOwnedContents(
    consecutivePaste: Bool, lostOwnership: Bool
  ) async throws {
    let pasteboard = FakeClipboardPasteboard(name: "board", text: "original")
    let cgEventClient = MockCGEventClient()
    let paster = ClipboardPaster(cgEventClient: cgEventClient)
    let target = MockClipboardPasteTarget()
    if consecutivePaste {
      try await paster.paste(text: "first", to: target, using: pasteboard, pasteDelay: 60)
      #expect(pasteboard.text == "first")
    }
    let earlierPasteCount = consecutivePaste ? 1 : 0

    pasteboard.writeFailure = { [unowned pasteboard] text in
      #expect(text == "failed")
      #expect(pasteboard.snapshot().isEmpty)
      if lostOwnership {
        pasteboard.copy("new copy")
      }
    }
    await #expect(throws: ClipboardPasterError.failedToWriteClipboard) {
      try await paster.paste(text: "failed", to: target, using: pasteboard, pasteDelay: 0)
    }
    #expect(target.activateCallCount == earlierPasteCount)
    #expect(cgEventClient.simulatePasteCallCount == earlierPasteCount)

    paster.restoreClipboard()
    #expect(pasteboard.text == (lostOwnership ? "new copy" : "original"))
  }

  @Test func savePasteboardEmpty() {
    let pb = makeTestPasteboard()
    pb.clearContents()
    let items = savePasteboard(pb)
    #expect(items.isEmpty)
  }

  @Test func restorePasteboardMultipleTypes() {
    let pb = makeTestPasteboard()
    pb.clearContents()
    let item = NSPasteboardItem()
    item.setString("text", forType: .string)
    item.setString("<p>html</p>", forType: .html)
    pb.writeObjects([item])
    let saved = savePasteboard(pb)
    pb.clearContents()
    pb.setString("overwritten", forType: .string)
    #expect(restorePasteboard(pb, from: saved))
    #expect(pb.string(forType: .string) == "text")
    let htmlData = pb.data(forType: .html)
    #expect(htmlData != nil)
    #expect(String(data: htmlData!, encoding: .utf8) == "<p>html</p>")
  }

  @Test func restorePasteboardFromEmpty() {
    let pb = makeTestPasteboard()
    pb.clearContents()
    pb.setString("something", forType: .string)
    #expect(restorePasteboard(pb, from: []))
    #expect(pb.string(forType: .string) == nil)
  }

  @Test func clipboardPasterNotTrustedThrows() async {
    let client = MockCGEventClient()
    client.trusted = false
    let paster = ClipboardPaster(cgEventClient: client)
    let app = NSRunningApplication.current
    await #expect(throws: ClipboardPasterError.accessibilityNotTrusted) {
      try await paster.paste(text: "test", to: app, using: makeTestPasteboard(), pasteDelay: 0.1)
    }
  }

  @Test func clipboardPasterRechecksTrustOnRetry() async throws {
    let client = MockCGEventClient()
    client.trusted = false
    let paster = ClipboardPaster(cgEventClient: client)
    let target = MockClipboardPasteTarget()
    let pasteboard = makeTestPasteboard()

    await #expect(throws: ClipboardPasterError.accessibilityNotTrusted) {
      try await paster.paste(text: "first", to: target, using: pasteboard, pasteDelay: 0.1)
    }

    client.trusted = true
    try await paster.paste(text: "second", to: target, using: pasteboard, pasteDelay: 0.1)

    #expect(client.simulatePasteCallCount == 1)
    #expect(target.activateCallCount == 1)
    #expect(pasteboard.string(forType: .string) == "second")
  }

  @Test func clipboardPasterSimulatePasteErrorPropagates() async {
    let client = MockCGEventClient()
    client.simulatePasteError = ClipboardPasterError.failedToCreateCGEvent
    let paster = ClipboardPaster(cgEventClient: client)
    let target = MockClipboardPasteTarget()
    let pasteboard = makeTestPasteboard()
    pasteboard.clearContents()
    pasteboard.setString("original", forType: .string)
    await #expect(throws: ClipboardPasterError.failedToCreateCGEvent) {
      try await paster.paste(text: "test", to: target, using: pasteboard, pasteDelay: 0.1)
    }
    #expect(client.simulatePasteCallCount == 1)
    #expect(target.activateCallCount == 1)
    #expect(pasteboard.string(forType: .string) == "test")

    paster.restoreClipboard()
    #expect(pasteboard.string(forType: .string) == "original")
  }

  @Test func clipboardPasterRestoresAfterDelay() async throws {
    let paster = ClipboardPaster(cgEventClient: MockCGEventClient())
    let pasteboard = makeTestPasteboard()
    pasteboard.clearContents()
    pasteboard.setString("original", forType: .string)
    defer { paster.restoreClipboard() }

    try await paster.paste(
      text: "temporary", to: MockClipboardPasteTarget(), using: pasteboard, pasteDelay: 0.2)
    #expect(pasteboard.string(forType: .string) == "temporary")
    #expect(await waitForString("original", on: pasteboard))
  }

  @Test func finishingPendingRestoreKeepsTheOriginalAfterTheWaitIsReplaced() async throws {
    let paster = ClipboardPaster(cgEventClient: MockCGEventClient())
    let target = MockClipboardPasteTarget()
    let pasteboard = makeTestPasteboard()
    defer { pasteboard.releaseGlobally() }
    pasteboard.clearContents()
    try #require(pasteboard.setString("original", forType: .string))

    try await paster.paste(
      text: "first", to: target, using: pasteboard, pasteDelay: 60, waitAfterActivation: {})
    let finishing = Task.immediate {
      await paster.finishPendingRestore()
      return pasteboard.string(forType: .string)
    }
    var secondPasteWait: CheckedContinuation<Void, Never>?
    let secondPaste = Task.immediate {
      try await paster.paste(
        text: "second", to: target, using: pasteboard, pasteDelay: 60,
        waitAfterActivation: {
          await withCheckedContinuation { secondPasteWait = $0 }
        })
    }
    let resumeSecondPaste = try #require(secondPasteWait)
    #expect(pasteboard.string(forType: .string) == "second")
    #expect(await finishing.value == "original")
    resumeSecondPaste.resume()
    await #expect(throws: CancellationError.self) { try await secondPaste.value }
  }

  @Test func finishingPendingRestoreBeforeSendRestoresWithoutPostingPaste() async throws {
    let client = MockCGEventClient()
    let paster = ClipboardPaster(cgEventClient: client)
    let target = MockClipboardPasteTarget()
    let pasteboard = makeTestPasteboard()
    defer { pasteboard.releaseGlobally() }
    pasteboard.clearContents()
    try #require(pasteboard.setString("original", forType: .string))

    let paste = Task.immediate {
      try await paster.paste(text: "temporary", to: target, using: pasteboard, pasteDelay: 60)
    }
    #expect(pasteboard.string(forType: .string) == "temporary")
    await paster.finishPendingRestore()

    #expect(pasteboard.string(forType: .string) == "original")
    await #expect(throws: CancellationError.self) { try await paste.value }
    #expect(client.simulatePasteCallCount == 0)
  }

  @Test func clipboardPasterUsesDelayOfEachOperation() async throws {
    let paster = ClipboardPaster(cgEventClient: MockCGEventClient())
    let target = MockClipboardPasteTarget()
    let pasteboard = makeTestPasteboard()
    pasteboard.clearContents()
    pasteboard.setString("original", forType: .string)
    defer { paster.restoreClipboard() }

    try await paster.paste(text: "first", to: target, using: pasteboard, pasteDelay: 0.1)
    #expect(await waitForString("original", on: pasteboard))
    try await paster.paste(text: "second", to: target, using: pasteboard, pasteDelay: 0.5)
    try await Task.sleep(for: .milliseconds(250))
    #expect(pasteboard.string(forType: .string) == "second")
    #expect(await waitForString("original", on: pasteboard))
  }

  @Test func clipboardPasterRestoresOriginalAfterContinuousPastes() async throws {
    let paster = ClipboardPaster(cgEventClient: MockCGEventClient())
    let target = MockClipboardPasteTarget()
    let pasteboard = makeTestPasteboard()
    pasteboard.clearContents()
    pasteboard.setString("original", forType: .string)
    defer { paster.restoreClipboard() }

    try await paster.paste(text: "first", to: target, using: pasteboard, pasteDelay: 0.5)
    #expect(pasteboard.string(forType: .string) == "first")

    try await paster.paste(text: "second", to: target, using: pasteboard, pasteDelay: 0.5)
    #expect(pasteboard.string(forType: .string) == "second")
    #expect(await waitForString("original", on: pasteboard))
  }

  @Test(arguments: [false, true])
  func clipboardPasterRestoresOnlyWithoutAnExternalCopy(copied: Bool) async throws {
    let paster = ClipboardPaster(cgEventClient: MockCGEventClient())
    let target = MockClipboardPasteTarget()
    let pasteboard = FakeClipboardPasteboard(name: "board", text: "original")
    defer { paster.restoreClipboard() }

    try await paster.paste(
      text: "temporary", to: target, using: pasteboard, pasteDelay: 60, waitAfterActivation: {})
    #expect(pasteboard.text == "temporary")
    if copied {
      pasteboard.copy("external copy")
    }

    paster.restoreClipboard()
    #expect(pasteboard.text == (copied ? "external copy" : "original"))
  }

  @Test(arguments: [false, true])
  func clipboardPasterRestoresEachPasteboardWhenSwitching(copiedOnFirst: Bool) async throws {
    let paster = ClipboardPaster(cgEventClient: MockCGEventClient())
    let target = MockClipboardPasteTarget()
    let first = FakeClipboardPasteboard(name: "first", text: "first original")
    let second = FakeClipboardPasteboard(name: "second", text: "second original")
    defer { paster.restoreClipboard() }

    try await paster.paste(
      text: "first paste", to: target, using: first, pasteDelay: 60, waitAfterActivation: {})
    #expect(first.text == "first paste")
    if copiedOnFirst {
      first.copy("external copy")
    }

    try await paster.paste(
      text: "second paste", to: target, using: second, pasteDelay: 60, waitAfterActivation: {})
    #expect(second.text == "second paste")
    let expectedFirst = copiedOnFirst ? "external copy" : "first original"
    #expect(first.text == expectedFirst)

    paster.restoreClipboard()
    #expect(second.text == "second original")
    #expect(first.text == expectedFirst)
  }

  @Test(arguments: [false, true], [false, true])
  func clipboardPasterPreservesNewCopy(historyCopy: Bool, immediate: Bool) async throws {
    let pasteboard = makeTestPasteboard()
    pasteboard.clearContents()
    pasteboard.setString("original", forType: .string)
    let paster = ClipboardPaster(cgEventClient: MockCGEventClient())
    defer { paster.restoreClipboard() }
    try await paster.paste(
      text: "temporary", to: MockClipboardPasteTarget(), using: pasteboard, pasteDelay: 0.15)

    if historyCopy {
      let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
        UUID().uuidString)
      let history = HistoryStore(directoryURL: directory)
      let entry = HistoryEntry(text: "new copy")
      #expect(history.copyToClipboard(entry: entry, using: pasteboard))
    } else {
      pasteboard.clearContents()
      pasteboard.setString("new copy", forType: .string)
    }
    let copyCount = pasteboard.changeCount
    if immediate { paster.restoreClipboard() }
    // Observe past the restore deadline, including a cancelled immediate-restore task.
    try await Task.sleep(for: .milliseconds(300))
    #expect(pasteboard.string(forType: .string) == "new copy")
    #expect(pasteboard.changeCount == copyCount)
  }

  @Test func clipboardPasterPreservesSameTextCopiedAgain() async throws {
    let pasteboard = makeTestPasteboard()
    pasteboard.clearContents()
    pasteboard.setString("original", forType: .string)
    let paster = ClipboardPaster(cgEventClient: MockCGEventClient())
    defer { paster.restoreClipboard() }
    try await paster.paste(
      text: "temporary", to: MockClipboardPasteTarget(), using: pasteboard, pasteDelay: 0.15)
    pasteboard.clearContents()
    pasteboard.setString("temporary", forType: .string)
    let copyCount = pasteboard.changeCount
    try await Task.sleep(for: .milliseconds(300))
    #expect(pasteboard.string(forType: .string) == "temporary")
    #expect(pasteboard.changeCount == copyCount)
  }

  @Test func clipboardPasterRestoresNewCopyAfterNextPaste() async throws {
    let pasteboard = makeTestPasteboard()
    pasteboard.clearContents()
    pasteboard.setString("original", forType: .string)
    let paster = ClipboardPaster(cgEventClient: MockCGEventClient())
    let target = MockClipboardPasteTarget()
    defer { paster.restoreClipboard() }
    try await paster.paste(text: "first", to: target, using: pasteboard, pasteDelay: 0.3)
    pasteboard.clearContents()
    pasteboard.setString("new copy", forType: .string)
    try await paster.paste(text: "second", to: target, using: pasteboard, pasteDelay: 0.3)
    #expect(await waitForString("new copy", on: pasteboard))
  }

  @Test func clipboardPasterTargetTerminatedThrows() async {
    let client = MockCGEventClient()
    let paster = ClipboardPaster(cgEventClient: client)
    let target = MockClipboardPasteTarget()
    target.isTerminated = true
    await #expect(throws: ClipboardPasterError.targetAppTerminated) {
      try await paster.paste(text: "test", to: target, using: makeTestPasteboard(), pasteDelay: 0.1)
    }
    #expect(client.simulatePasteCallCount == 0)
    #expect(target.activateCallCount == 0)
  }

  @Test func clipboardPasterDoesNotSendWhenActivationIsRefused() async {
    let client = MockCGEventClient()
    let paster = ClipboardPaster(cgEventClient: client)
    let target = MockClipboardPasteTarget()
    target.acceptsActivation = false
    defer { paster.restoreClipboard() }

    await #expect(throws: ClipboardPasterError.targetAppNotFrontmost) {
      try await paster.paste(text: "test", to: target, using: makeTestPasteboard(), pasteDelay: 0.1)
    }
    #expect(target.activateCallCount == 1)
    #expect(client.simulatePasteCallCount == 0)
  }

  @Test func clipboardPasterDoesNotSendAfterFocusChanges() async {
    let client = MockCGEventClient()
    let paster = ClipboardPaster(cgEventClient: client)
    let target = MockClipboardPasteTarget()
    let pasteboard = makeTestPasteboard()
    defer { paster.restoreClipboard() }

    let paste = Task.immediate { @MainActor in
      try await paster.paste(text: "test", to: target, using: pasteboard, pasteDelay: 0.1)
    }
    #expect(target.isFrontmost)
    target.isFrontmost = false

    await #expect(throws: ClipboardPasterError.targetAppNotFrontmost) {
      try await paste.value
    }
    #expect(client.simulatePasteCallCount == 0)
  }

  @Test func clipboardPasterTargetTerminatingAfterActivationPreventsSending() async {
    let client = MockCGEventClient()
    let paster = ClipboardPaster(cgEventClient: client)
    let target = MockClipboardPasteTarget()
    let pasteboard = makeTestPasteboard()
    pasteboard.clearContents()
    pasteboard.setString("original", forType: .string)

    let paste = Task.immediate { @MainActor in
      try await paster.paste(text: "test", to: target, using: pasteboard, pasteDelay: 0.1)
    }
    #expect(target.activateCallCount == 1)
    #expect(client.simulatePasteCallCount == 0)
    target.isTerminated = true
    target.isFrontmost = false

    await #expect(throws: ClipboardPasterError.targetAppTerminated) {
      try await paste.value
    }
    #expect(client.simulatePasteCallCount == 0)
    paster.restoreClipboard()
    #expect(pasteboard.string(forType: .string) == "original")
  }
}
