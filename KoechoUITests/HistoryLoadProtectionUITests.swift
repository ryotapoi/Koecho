import Foundation
import XCTest

@MainActor
final class HistoryLoadProtectionUITests: XCTestCase {
  private var fixtureHome: URL!
  private var historyURL: URL!
  private var app: XCUIApplication!

  override func setUp() async throws {
    continueAfterFailure = false
    let appPath = try XCTUnwrap(
      ProcessInfo.processInfo.environment["KOECHO_HISTORY_UI_TEST_APP_PATH"],
      "Run this suite with scripts/verify.py history-ui-tests --run <run>."
    )
    let appURL = URL(fileURLWithPath: appPath)
    let bundleIdentifier = try XCTUnwrap(Bundle(url: appURL)?.bundleIdentifier)
    XCTAssertTrue(bundleIdentifier.hasSuffix(".HistoryUITest"))
    fixtureHome = FileManager.default.temporaryDirectory
      .appendingPathComponent("koecho-history-ui-test-\(UUID().uuidString)")
    historyURL = fixtureHome.appendingPathComponent(
      "Library/Application Support/\(bundleIdentifier)/history.json"
    )
    try FileManager.default.createDirectory(
      at: historyURL.deletingLastPathComponent(), withIntermediateDirectories: true
    )
    try Data("invalid history".utf8).write(
      to: historyURL,
      options: .atomic
    )

    app = XCUIApplication(url: appURL)
    app.launchArguments = [
      "-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-voiceInputMode", "off",
    ]
    app.launchEnvironment["KOECHO_HISTORY_UI_TEST"] = "1"
    app.launchEnvironment["CFFIXED_USER_HOME"] = fixtureHome.path
    app.launch()
  }

  override func tearDown() async throws {
    app?.terminate()
    if let fixtureHome { try? FileManager.default.removeItem(at: fixtureHome) }
  }

  func testHistoryResetRequiresConfirmationAndRestoresNormalHistory() throws {
    dismissLoadAlert(containing: ["History could not be loaded"])
    openHistorySettings()

    let resetButton = app.buttons["Reset History"]
    XCTAssertTrue(resetButton.waitForExistence(timeout: 5))
    resetButton.click()

    let resetDialog = app.sheets["alert"]
    if !resetDialog.waitForExistence(timeout: 2) {
      let hierarchy = XCTAttachment(string: app.debugDescription)
      hierarchy.name = "Missing reset confirmation UI hierarchy"
      hierarchy.lifetime = .keepAlways
      add(hierarchy)
      addScreenshot(named: "Missing reset confirmation")
      XCTFail("The reset confirmation did not appear as a sheet")
      return
    }
    resetDialog.buttons["Cancel"].click()
    XCTAssertEqual(try Data(contentsOf: historyURL), Data("invalid history".utf8))

    resetButton.click()
    XCTAssertTrue(resetDialog.waitForExistence(timeout: 2))
    resetDialog.buttons["Reset History"].click()

    let clearedHistory = try Data(contentsOf: historyURL)
    XCTAssertEqual(try JSONDecoder().decode([String].self, from: clearedHistory), [])

    app.terminate()
    app.launch()
    XCTAssertFalse(app.dialogs["alert"].waitForExistence(timeout: 2))
  }

  func testHistoryAndSettingsFailuresAreCombinedInOneDialog() {
    app.terminate()
    app.launchArguments += [
      "-scripts", "invalid", "-historyMaxCount", "invalid", "-historyRetentionDays", "invalid",
    ]
    app.launch()

    dismissLoadAlert(containing: [
      "Scripts are protected",
      "History could not be loaded",
      "History cleanup is paused",
      "Max entries",
      "Retention days",
    ])
  }

  private func dismissLoadAlert(containing descriptions: [String]) {
    let alert = app.dialogs["alert"]
    if !alert.waitForExistence(timeout: 5) {
      let hierarchy = XCTAttachment(string: app.debugDescription)
      hierarchy.name = "Missing alert UI hierarchy"
      hierarchy.lifetime = .keepAlways
      add(hierarchy)
      addScreenshot(named: "Missing history load alert")
      XCTFail("The history load alert did not appear")
      return
    }
    for description in descriptions {
      let text = alert.staticTexts.matching(
        NSPredicate(format: "value CONTAINS %@", description)
      ).firstMatch
      XCTAssertTrue(text.exists)
    }
    addScreenshot(named: "History load alert")

    app.activate()
    alert.buttons["OK"].click()
    let dialogs = app.dialogs.matching(NSPredicate(format: "label == %@", "alert"))
    let dismissed = expectation(
      for: NSPredicate(format: "count == 0"),
      evaluatedWith: dialogs
    )
    wait(for: [dismissed], timeout: 2)
    addScreenshot(named: "History load alert dismissed")
  }

  private func addScreenshot(named name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  private func openHistorySettings() {
    app.activate()
    let statusItem = app.statusItems["MenuBarIcon"]
    XCTAssertTrue(statusItem.waitForExistence(timeout: 10))
    statusItem.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
    let settingsItem = statusItem.menuItems["Settings..."]
    XCTAssertTrue(settingsItem.waitForExistence(timeout: 2))
    // Closed menu items can exist with an empty frame, so wait for the visible menu.
    let visibleSettingsItem = XCTNSPredicateExpectation(
      predicate: NSPredicate { _, _ in
        let frame = settingsItem.frame
        return settingsItem.exists && settingsItem.isHittable
          && !frame.isEmpty && frame.origin.x.isFinite && frame.origin.y.isFinite
          && frame.size.width.isFinite && frame.size.height.isFinite
      },
      object: settingsItem
    )
    guard XCTWaiter.wait(for: [visibleSettingsItem], timeout: 5) == .completed else {
      let hierarchy = XCTAttachment(string: app.debugDescription)
      hierarchy.name = "Settings menu did not open UI hierarchy"
      hierarchy.lifetime = .keepAlways
      add(hierarchy)
      addScreenshot(named: "Settings menu did not open")
      XCTFail("The Settings menu item did not become visible and hittable")
      return
    }
    // Click the visible item directly to avoid XCTest reopening the already open menu.
    settingsItem.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()

    let settingsWindow = app.windows["Settings"]
    XCTAssertTrue(settingsWindow.waitForExistence(timeout: 5))
    settingsWindow.outlines["Sidebar"].staticTexts["History"].click()
  }
}
