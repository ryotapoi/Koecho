import KoechoPlatform

@MainActor
final class AppTermination {
  let paster: ClipboardPaster
  private var isQuitting = false

  init(paster: ClipboardPaster = ClipboardPaster()) {
    self.paster = paster
  }

  func quit(
    finishingPanel: (@MainActor () async -> Void)? = nil, terminate: @escaping @MainActor () -> Void
  ) {
    guard !isQuitting else { return }
    guard finishingPanel != nil || paster.hasPendingRestore else {
      terminate()
      return
    }
    isQuitting = true
    Task {
      await finishingPanel?()
      if paster.hasPendingRestore { await paster.finishPendingRestore() }
      terminate()
      isQuitting = false
    }
  }
}
