import AppKit
import Foundation

@testable import Koecho

final class TestRunningApplication: NSRunningApplication, @unchecked Sendable {
  private let pid: pid_t

  init(pid: pid_t) {
    self.pid = pid
    super.init()
  }

  override var processIdentifier: pid_t { pid }
}

@MainActor
final class MockForegroundApplications {
  let applicationA = TestRunningApplication(pid: 100_001)
  let applicationB = TestRunningApplication(pid: 100_002)
  private let notifications = NotificationCenter()
  var frontmostApplication: NSRunningApplication?

  init() {
    frontmostApplication = applicationA
  }

  func activate(_ application: NSRunningApplication) {
    frontmostApplication = application
    notifications.post(
      name: NSWorkspace.didActivateApplicationNotification, object: nil,
      userInfo: [NSWorkspace.applicationUserInfoKey: application]
    )
  }

  func makeMonitor() -> ForegroundApplications {
    ForegroundApplications(
      readFrontmostApplication: { self.frontmostApplication }, notifications: notifications
    )
  }
}
