import AppKit
import Observation

@MainActor @Observable
final class ForegroundApplications {
  private enum PasteTargetPin {
    case unpinned
    case awaitingApplication
    case pinned(NSRunningApplication)

    var application: NSRunningApplication? {
      if case .pinned(let application) = self { return application }
      return nil
    }
  }

  private let readFrontmostApplication: () -> NSRunningApplication?
  @ObservationIgnored private var activationObserver: NotificationCenter.ObservationToken?
  private var lastObservedExternalApplication: NSRunningApplication?
  private var lastRoundExternalApplication: NSRunningApplication?
  private var pasteTargetPin: PasteTargetPin = .unpinned

  var displayedPasteTarget: NSRunningApplication? {
    pasteTargetPin.application ?? lastRoundExternalApplication
  }

  var isPasteTargetPinned: Bool {
    if case .unpinned = pasteTargetPin { return false }
    return true
  }

  convenience init() {
    let workspace = NSWorkspace.shared
    self.init(
      readFrontmostApplication: { workspace.frontmostApplication },
      notifications: workspace.notificationCenter
    )
  }

  init(
    readFrontmostApplication: @escaping () -> NSRunningApplication?,
    notifications: NotificationCenter
  ) {
    self.readFrontmostApplication = readFrontmostApplication
    activationObserver = notifications.addObserver(
      of: NSWorkspace.self, for: .didActivateApplication
    ) { [weak self] message in
      self?.observe(message.application)
    }
    observe(readFrontmostApplication())
  }

  func beginPanelRound(pinInitialApplication: Bool) -> NSRunningApplication? {
    pasteTargetPin = .unpinned
    lastRoundExternalApplication = nil
    let application = readFrontmostApplication()
    observe(application)
    if pinInitialApplication {
      let target =
        application == .current
        ? lastObservedExternalApplication : lastRoundExternalApplication
      pasteTargetPin = target.map(PasteTargetPin.pinned) ?? .awaitingApplication
    }
    return application
  }

  func togglePasteTargetPin(for displayedApplication: NSRunningApplication?) {
    switch pasteTargetPin {
    case .unpinned:
      if let displayedApplication { pasteTargetPin = .pinned(displayedApplication) }
    case .awaitingApplication, .pinned:
      pasteTargetPin = .unpinned
    }
  }

  func pasteTargetAtConfirm() -> NSRunningApplication? {
    if let pinnedApplication = pasteTargetPin.application { return pinnedApplication }
    guard let application = readFrontmostApplication() else { return nil }
    observe(application)
    return application == NSRunningApplication.current ? lastRoundExternalApplication : application
  }

  private func observe(_ application: NSRunningApplication?) {
    if let application, application != NSRunningApplication.current {
      lastObservedExternalApplication = application
      lastRoundExternalApplication = application
      if case .awaitingApplication = pasteTargetPin {
        pasteTargetPin = .pinned(application)
      }
    }
  }
}
