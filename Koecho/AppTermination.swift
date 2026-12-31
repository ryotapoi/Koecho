import KoechoPlatform

@MainActor
final class AppTermination {
  let paster: ClipboardPaster
  private var isWaitingForRestoration = false

  init(paster: ClipboardPaster = ClipboardPaster()) {
    self.paster = paster
  }

  func quit(
    finishingPanel: (@MainActor () async -> Void)? = nil, terminate: @escaping @MainActor () -> Void
  ) {
    guard !isWaitingForRestoration else { return }
    guard finishingPanel != nil || paster.hasPendingRestore else {
      terminate()
      return
    }
    isWaitingForRestoration = true
    Task {
      await finishingPanel?()
      if paster.hasPendingRestore { await paster.finishPendingRestore() }
      terminate()
      isWaitingForRestoration = false
    }
  }
}
