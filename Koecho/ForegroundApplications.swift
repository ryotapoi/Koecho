import AppKit
import Observation

@MainActor @Observable
final class ForegroundApplications {
  private let readFrontmostApplication: () -> NSRunningApplication?
  @ObservationIgnored private var activationObserver: NotificationCenter.ObservationToken?
  private var lastExternalApplication: NSRunningApplication?
  private var pinnedApplication: NSRunningApplication?

  var displayedPasteTarget: NSRunningApplication? {
    pinnedApplication ?? lastExternalApplication
  }

  var isPasteTargetPinned: Bool { pinnedApplication != nil }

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
  }

  func beginPanelRound() -> NSRunningApplication? {
    pinnedApplication = nil
    lastExternalApplication = nil
    let application = readFrontmostApplication()
    observe(application)
    return application
  }

  func togglePasteTargetPin(for displayedApplication: NSRunningApplication) {
    pinnedApplication = pinnedApplication == nil ? displayedApplication : nil
  }

  func pasteTargetAtConfirm() -> NSRunningApplication? {
    if let pinnedApplication { return pinnedApplication }
    guard let application = readFrontmostApplication() else { return nil }
    observe(application)
    return application == NSRunningApplication.current ? lastExternalApplication : application
  }

  private func observe(_ application: NSRunningApplication?) {
    if let application, application != NSRunningApplication.current {
      lastExternalApplication = application
    }
  }
}
