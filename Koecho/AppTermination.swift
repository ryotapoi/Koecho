import KoechoPlatform

@MainActor
final class AppTermination {
  let paster: ClipboardPaster
  private var isWaitingForRestoration = false

  init(paster: ClipboardPaster = ClipboardPaster()) {
    self.paster = paster
  }

  func quit(terminate: @escaping @MainActor () -> Void) {
    guard !isWaitingForRestoration else { return }
    guard paster.hasPendingRestore else {
      terminate()
      return
    }
    isWaitingForRestoration = true
    Task {
      await paster.finishPendingRestore()
      terminate()
      isWaitingForRestoration = false
    }
  }
}
