import AppKit
import KoechoPlatform

@MainActor
final class AppTermination: NSObject, NSApplicationDelegate {
  let paster: ClipboardPaster
  var finishPanel: (@MainActor () async -> Void)?
  private var isFinishing = false

  init(paster: ClipboardPaster) {
    self.paster = paster
  }

  override convenience init() {
    self.init(paster: ClipboardPaster())
  }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    finishBeforeTerminating { sender.reply(toApplicationShouldTerminate: true) }
  }

  func finishBeforeTerminating(
    allowTermination: @escaping @MainActor () -> Void
  ) -> NSApplication.TerminateReply {
    guard !isFinishing else { return .terminateLater }
    guard finishPanel != nil || paster.hasPendingRestore else { return .terminateNow }
    isFinishing = true
    Task {
      await finishPanel?()
      if paster.hasPendingRestore { await paster.finishPendingRestore() }
      allowTermination()
    }
    return .terminateLater
  }
}
