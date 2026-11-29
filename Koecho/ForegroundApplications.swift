import AppKit

@MainActor
final class ForegroundApplications {
  private let readFrontmostApplication: () -> NSRunningApplication?
  private var activationObserver: NotificationCenter.ObservationToken?
  private var lastExternalApplication: NSRunningApplication?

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
    lastExternalApplication = nil
    let application = readFrontmostApplication()
    observe(application)
    return application
  }

  func pasteTargetAtConfirm() -> NSRunningApplication? {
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
