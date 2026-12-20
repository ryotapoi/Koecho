import AppKit
import Foundation
import KoechoCore
import KoechoPlatform
import SwiftUI
import Testing

@testable import Koecho

@MainActor
struct AppStartupSettingsTests {
  @Test func ownedHostedDefaultsCleanupPreservesOtherSuitesAndOwnership() throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("koecho-owned-defaults-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let owner = try HostedTestDefaults(directory: directory, runID: "fixture-run")
    let other = try HostedTestDefaults(directory: directory, runID: "other-run")
    defer {
      _ = try? owner.cleanup()
      _ = try? other.cleanup()
    }
    owner.defaults.set("owned", forKey: "sentinel")
    other.defaults.set("preserved", forKey: "sentinel")
    let record = try JSONDecoder().decode(
      HostedTestDefaults.Record.self, from: Data(contentsOf: owner.recordURL))
    #expect(record.suiteName == "com.ryotapoi.Koecho.hosted-tests-\(record.launchID)")
    #expect(record.runID == "fixture-run")
    #expect(record.pid == ProcessInfo.processInfo.processIdentifier)
    #expect(!record.started.isEmpty && !record.command.isEmpty)
    #expect(try owner.cleanup())
    #expect(owner.defaults.persistentDomain(forName: record.suiteName)?.isEmpty != false)
    let plist = FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Library/Preferences/\(record.suiteName).plist")
    #expect(!FileManager.default.fileExists(atPath: plist.path))
    #expect(other.defaults.string(forKey: "sentinel") == "preserved")
    #expect(try owner.cleanup())
    let completed = try JSONDecoder().decode(
      HostedTestDefaults.Record.self, from: Data(contentsOf: owner.recordURL))
    #expect(completed.appCleanup)
  }

  @Test func historyUsesRuntimeIdentityAndVerificationOperationsAreIsolated() throws {
    let support = FileManager.default.temporaryDirectory
      .appendingPathComponent("koecho-history-startup-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: support) }
    let suite = "koecho-history-startup-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = HistorySettings(defaults: defaults)
    let legacy = support.appendingPathComponent("com.ryotapoi.koecho")
    HistoryStore(directoryURL: legacy).add(text: "legacy", settings: settings)
    let normal = KoechoApp.makeInitialHistoryStore(
      startupMode: .normal, bundleIdentifier: "com.ryotapoi.Koecho", applicationSupportURL: support
    )
    #expect(normal.entries.map(\.text) == ["legacy"])
    let normalFile = support.appendingPathComponent("com.ryotapoi.Koecho/history.json")
    let normalData = try Data(contentsOf: normalFile)
    // Keep a legacy fixture even when the migration moved the original file.
    if !FileManager.default.fileExists(atPath: legacy.appendingPathComponent("history.json").path) {
      HistoryStore(directoryURL: legacy).add(text: "old fixture", settings: settings)
    }
    let legacyFile = legacy.appendingPathComponent("history.json")
    let legacyData = try Data(contentsOf: legacyFile)
    let verification = KoechoApp.makeInitialHistoryStore(
      startupMode: .normal, bundleIdentifier: "com.ryotapoi.Koecho.Verification",
      applicationSupportURL: support
    )
    #expect(verification.entries.isEmpty)
    verification.purge(settings: settings)
    verification.add(text: "verification", settings: settings)
    let verificationFile = support.appendingPathComponent(
      "com.ryotapoi.Koecho.Verification/history.json")
    #expect(FileManager.default.fileExists(atPath: verificationFile.path))
    verification.deleteEntry(id: try #require(verification.entries.first).id)
    verification.add(text: "clear", settings: settings)
    #expect(verification.clear())
    #expect(try Data(contentsOf: normalFile) == normalData)
    #expect(try Data(contentsOf: legacyFile) == legacyData)
    let mixedCase = KoechoApp.makeInitialHistoryStore(
      startupMode: .normal, bundleIdentifier: "Example.MixedCASE", applicationSupportURL: support
    )
    mixedCase.add(text: "case", settings: settings)
    #expect(
      FileManager.default.fileExists(
        atPath: support.appendingPathComponent("Example.MixedCASE/history.json").path))
  }

  @Test func hostedStartupIsolatesHistoryBeforeResolvingNormalStorage() throws {
    #expect(KoechoApp.isTesting)
    let testing = FileManager.default.temporaryDirectory
      .appendingPathComponent("koecho-hosted-history-fixture-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: testing) }
    var accessedNormalStorage = false
    func normalSupport() -> URL {
      accessedNormalStorage = true
      return URL(fileURLWithPath: "/unused")
    }
    let store = KoechoApp.makeInitialHistoryStore(
      applicationSupportURL: normalSupport(), testingDirectoryURL: testing
    )
    #expect(!accessedNormalStorage)
    #expect(store.entries.isEmpty)
    #expect(store.clear())
    #expect(
      FileManager.default.fileExists(atPath: testing.appendingPathComponent("history.json").path))
  }

  @Test func hostedStartupIsolatesSettingsBeforeNormalization() throws {
    #expect(KoechoApp.isTesting)
    let normalName = "koecho-startup-normal-\(UUID().uuidString)"
    let hostedName = "koecho-startup-hosted-\(UUID().uuidString)"
    let normal = try #require(UserDefaults(suiteName: normalName))
    let hosted = try #require(UserDefaults(suiteName: hostedName))
    defer {
      normal.removePersistentDomain(forName: normalName)
      hosted.removePersistentDomain(forName: hostedName)
    }
    let fixture: [String: Any] = [
      "scriptTimeout": "invalid-timeout",
      "voiceInputMode": "dictation",
      "voiceInputShortcut": Data([0xFF]),
      "audioInputDeviceUID": "normal-only-device",
    ]
    normal.setPersistentDomain(fixture, forName: normalName)
    var accessedNormalDefaults = false
    func normalDefaults() -> UserDefaults {
      accessedNormalDefaults = true
      return normal
    }

    // Use the same default test detection and construction as the App's @State.
    let state = KoechoApp.makeInitialAppState(
      normalDefaults: normalDefaults(), testingSuiteName: hostedName
    )
    #expect(!accessedNormalDefaults)
    #expect(state.settings.script.scriptTimeout == 30)
    #expect(state.settings.voiceInput.audioInputDeviceUID == nil)
    #expect(state.settings.loadFailures.isEmpty)
    #expect(hosted.string(forKey: "voiceInputMode") == "on")
    #expect(hosted.double(forKey: "scriptTimeout") == 30)
    let shortcutData = try #require(hosted.data(forKey: "voiceInputShortcut"))
    #expect(
      try JSONDecoder().decode(ShortcutKey.self, from: shortcutData)
        == ShortcutKey(modifiers: [.control], character: "v")!)

    state.settings.script.scriptTimeout = 17
    state.settings.voiceInput.isVoiceInputEnabled = false
    #expect(hosted.double(forKey: "scriptTimeout") == 17)
    #expect(hosted.string(forKey: "voiceInputMode") == "off")
    let preserved = try #require(normal.persistentDomain(forName: normalName))
    #expect(NSDictionary(dictionary: preserved).isEqual(to: fixture))
    #expect(preserved["scriptTimeout"] is String)
    #expect(preserved["voiceInputMode"] is String)
    #expect(preserved["voiceInputShortcut"] is Data)
  }

  @Test func hostedStartupTakesPrecedenceOverPreview() {
    let startupMode = KoechoApp.StartupMode(isTesting: true, previewEnvironmentValue: "1")
    if case .hostedTest = startupMode { return }
    Issue.record("Hosted startup lost ownership of its settings suite")
  }

  @Test func previewStartupIsolatesSettingsAndHistoryBeforeResolvingNormalStorage() throws {
    let startupMode = KoechoApp.StartupMode(isTesting: false, previewEnvironmentValue: "1")
    guard case .preview(let previewSuite, let previewHistory) = startupMode else {
      Issue.record("Preview environment did not select isolated storage")
      return
    }
    let previewPlist = URL(fileURLWithPath: previewSuite + ".plist")
    #expect(
      previewPlist.deletingLastPathComponent().standardizedFileURL
        == FileManager.default.temporaryDirectory.standardizedFileURL)
    let normalSuite = "koecho-preview-normal-fixture-\(UUID().uuidString)"
    let normalDefaults = try #require(UserDefaults(suiteName: normalSuite))
    let previewDefaults = try #require(UserDefaults(suiteName: previewSuite))
    let normalSupport = FileManager.default.temporaryDirectory
      .appendingPathComponent("koecho-preview-support-fixture-\(UUID().uuidString)")
    defer {
      normalDefaults.removePersistentDomain(forName: normalSuite)
      previewDefaults.removePersistentDomain(forName: previewSuite)
      try? FileManager.default.removeItem(at: normalSupport)
      try? FileManager.default.removeItem(at: previewHistory)
    }
    let normalBundleID = "KoechoPreviewHistoryFixture"
    let normalHistory = normalSupport.appendingPathComponent(normalBundleID)
    let normalSettings = HistorySettings(defaults: normalDefaults)
    HistoryStore(directoryURL: normalHistory).add(text: "normal history", settings: normalSettings)
    let normalFile = normalHistory.appendingPathComponent("history.json")
    let normalData = try Data(contentsOf: normalFile)
    let normalPreferences = ["scriptTimeout": "invalid-timeout"]
    normalDefaults.setPersistentDomain(normalPreferences, forName: normalSuite)

    func resolveNormalDefaults() -> UserDefaults {
      Issue.record("Preview resolved normal defaults")
      return normalDefaults
    }
    func resolveNormalBundleID() -> String {
      Issue.record("Preview resolved the normal history bundle ID")
      return normalBundleID
    }
    func resolveNormalSupport() -> URL {
      Issue.record("Preview resolved the normal history directory")
      return normalSupport
    }

    let state = KoechoApp.makeInitialAppState(
      startupMode: startupMode, normalDefaults: resolveNormalDefaults())
    #expect(state.settings.loadFailures.isEmpty)
    #expect(state.settings.script.scriptTimeout == 30)
    state.settings.script.scriptTimeout = 17
    #expect(previewDefaults.double(forKey: "scriptTimeout") == 17)
    try #require(previewDefaults.synchronize())
    let preferences = try PropertyListSerialization.propertyList(
      from: Data(contentsOf: previewPlist), format: nil)
    #expect((preferences as? [String: Any])?["scriptTimeout"] as? Double == 17)
    let preserved = try #require(normalDefaults.persistentDomain(forName: normalSuite))
    #expect(NSDictionary(dictionary: preserved).isEqual(to: normalPreferences))

    let store = KoechoApp.makeInitialHistoryStore(
      startupMode: startupMode, bundleIdentifier: resolveNormalBundleID(),
      applicationSupportURL: resolveNormalSupport()
    )
    #expect(store.entries.isEmpty)
    store.add(text: "preview history", settings: state.settings.history)
    #expect(
      previewHistory.deletingLastPathComponent().standardizedFileURL
        == FileManager.default.temporaryDirectory.standardizedFileURL)
    #expect(
      FileManager.default.fileExists(
        atPath: previewHistory.appendingPathComponent("history.json").path))
    #expect(HistoryStore(directoryURL: previewHistory).entries.map(\.text) == ["preview history"])
    #expect(try Data(contentsOf: normalFile) == normalData)
  }

  @Test func hostedPanelSkipsFrameAutosaveAndNormalDefaults() throws {
    #expect(KoechoApp.isTesting)
    let suite = "koecho-panel-hosted-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    func normalDefaults() -> UserDefaults {
      Issue.record("Hosted panel read normal defaults")
      return defaults
    }

    let shouldCenter = KoechoApp.shouldCenterInputPanel(
      registerAutosaveName: { _ in Issue.record("Hosted panel registered an autosave name") },
      normalDefaults: normalDefaults()
    )
    #expect(shouldCenter)
  }

  @Test func normalPanelCentersOnlyWithoutASavedFrame() throws {
    let suite = "koecho-panel-normal-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    var registeredNames: [NSWindow.FrameAutosaveName] = []

    let firstLaunch = KoechoApp.shouldCenterInputPanel(
      isTesting: false, registerAutosaveName: { registeredNames.append($0) },
      normalDefaults: defaults
    )
    #expect(firstLaunch)

    let subsequentLaunch = KoechoApp.shouldCenterInputPanel(
      isTesting: false,
      registerAutosaveName: {
        registeredNames.append($0)
        defaults.set("120 180 460 320 0 0 1920 1080", forKey: "NSWindow Frame InputPanel")
      },
      normalDefaults: defaults
    )
    #expect(!subsequentLaunch)
    #expect(registeredNames == ["InputPanel", "InputPanel"])
  }

  private func historyLimitFields(in view: NSView) -> [NSTextField] {
    if let field = view as? NSTextField, field.isEditable { return [field] }
    return view.subviews.flatMap { historyLimitFields(in: $0) }
  }

  @Test(arguments: [false, true])
  func changingHistoryLimitShowsAlertOnlyWhenThisPurgeFails(changeRetentionDays: Bool) throws {
    let limit =
      changeRetentionDays ? \HistorySettings.historyRetentionDays : \HistorySettings.historyMaxCount
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("koecho-test-\(UUID())")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer {
      try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
      try? FileManager.default.removeItem(at: dir)
    }
    let suite = "test-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = HistorySettings(defaults: defaults)
    settings.historyMaxCount = 10
    settings.historyRetentionDays = 60
    let file = dir.appendingPathComponent("history.json")
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    try encoder.encode([
      HistoryEntry(text: "recent"),
      HistoryEntry(text: "old", timestamp: Date().addingTimeInterval(-20 * 86_400)),
      HistoryEntry(text: "older", timestamp: Date().addingTimeInterval(-25 * 86_400)),
    ]).write(to: file)
    let store = HistoryStore(directoryURL: dir)
    try #require(store.entries.count == 3)
    var isShowingClearError = false
    let alert = Binding(get: { isShowingClearError }, set: { isShowingClearError = $0 })
    let host = NSHostingView(
      rootView: HistorySettingsGroup(settings: settings, historyStore: store, isShowingClearError: alert)
        .environment(\.locale, Locale(identifier: "en_US"))
    )
    let window = NSWindow(contentViewController: NSViewController())
    window.contentView = host
    window.setContentSize(NSSize(width: 600, height: 240))
    defer {
      window.contentView = nil
      window.close()
    }
    host.layoutSubtreeIfNeeded()
    let placeholder = changeRetentionDays ? "30" : "500"
    let field = try #require(historyLimitFields(in: host).first { $0.placeholderString == placeholder })

    func commitLimit(_ value: String) throws {
      try #require(window.makeFirstResponder(field))
      let editor = try #require(field.currentEditor() as? NSTextView)
      editor.insertText(value, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
      try #require(window.makeFirstResponder(nil))
      #expect(settings[keyPath: limit] == Int(value))
    }

    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: dir.path)

    try commitLimit("2")
    #expect(isShowingClearError)
    alert.wrappedValue = false
    try commitLimit("30")
    #expect(!isShowingClearError)
    #expect(HistoryView(historyStore: store, historySettings: settings).saveWarning != nil)
    try commitLimit("2")
    #expect(isShowingClearError)

    alert.wrappedValue = false
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
    try commitLimit("1")
    #expect(!isShowingClearError)
    #expect(HistoryView(historyStore: store, historySettings: settings).saveWarning == nil)
  }

  @Test func historySettingsFieldsApplyLimitsOnlyAfterEditingEnds() throws {
    let suite = "koecho-history-field-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set("invalid", forKey: "historyMaxCount")
    defaults.set("invalid", forKey: "historyRetentionDays")
    let settings = HistorySettings(defaults: defaults)
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("history.json")
    let now = Date()
    let entries = (0..<502).map { index in
      let ageInDays =
        switch index {
        case ..<12: 5
        case ..<498: 20
        default: 40
        }
      return HistoryEntry(
        text: "Entry \(index)",
        timestamp: now.addingTimeInterval(-Double(ageInDays * 86_400 + index))
      )
    }
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    try encoder.encode(entries).write(to: file)
    let store = HistoryStore(directoryURL: directory)
    let host = NSHostingView(
      rootView: HistorySettingsGroup(
        settings: settings, historyStore: store, isShowingClearError: .constant(false)
      ).environment(\.locale, Locale(identifier: "en_US"))
    )
    let window = NSWindow(contentViewController: NSViewController())
    window.contentView = host
    window.setContentSize(NSSize(width: 600, height: 240))
    defer {
      window.contentView = nil
      window.close()
    }
    host.layoutSubtreeIfNeeded()

    let fields = historyLimitFields(in: host)
    for (placeholder, limit, value, expectedLimit, remainingCount) in [
      ("500", \HistorySettings.historyMaxCount, "+1,000", 1000, 502),
      ("500", \HistorySettings.historyMaxCount, "500", 500, 500),
      ("30", \HistorySettings.historyRetentionDays, "30", 30, 498),
      ("500", \HistorySettings.historyMaxCount, "25", 25, 25),
      ("30", \HistorySettings.historyRetentionDays, "15", 15, 12),
    ] {
      let field = try #require(fields.first { $0.placeholderString == placeholder })
      let previousValue = settings[keyPath: limit]
      let previousEntries = store.entries
      let previousData = try Data(contentsOf: file)
      if previousValue == nil { #expect(field.stringValue.isEmpty) }
      #expect(window.makeFirstResponder(field))
      let editor = try #require(field.currentEditor() as? NSTextView)
      editor.insertText(
        String(value.prefix(1)),
        replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
      #expect(settings[keyPath: limit] == previousValue)
      editor.insertText(String(value.dropFirst()), replacementRange: editor.selectedRange())
      #expect(settings[keyPath: limit] == previousValue)
      #expect(store.entries == previousEntries)
      #expect(try Data(contentsOf: file) == previousData)
      #expect(window.makeFirstResponder(nil))
      #expect(settings[keyPath: limit] == expectedLimit)
      let expectedIDs = entries.prefix(remainingCount).map(\.id)
      #expect(store.entries.map(\.id) == expectedIDs)
      #expect(HistoryStore(directoryURL: directory).entries.map(\.id) == expectedIDs)
    }

    let maxCount = try #require(fields.first { $0.placeholderString == "500" })
    let previousEntries = store.entries
    let previousData = try Data(contentsOf: file)
    for invalidValue in ["2.5", "2 days", "2e0"] {
      #expect(window.makeFirstResponder(maxCount))
      let editor = try #require(maxCount.currentEditor() as? NSTextView)
      editor.insertText(
        invalidValue, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
      #expect(window.makeFirstResponder(nil))
      #expect(settings.historyMaxCount == 25)
      #expect(store.entries == previousEntries)
      #expect(try Data(contentsOf: file) == previousData)
    }

    let reloaded = HistorySettings(defaults: try #require(UserDefaults(suiteName: suite)))
    #expect(reloaded.loadFailures.isEmpty)
    #expect(reloaded.historyMaxCount == 25)
    #expect(reloaded.historyRetentionDays == 15)

    #expect(window.makeFirstResponder(maxCount))
    let editor = try #require(maxCount.currentEditor() as? NSTextView)
    editor.insertText("-2", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
    #expect(window.makeFirstResponder(nil))
    #expect(settings.historyMaxCount == 1)
    #expect(store.entries.map(\.id) == [entries[0].id])
    #expect(HistoryStore(directoryURL: directory).entries.map(\.id) == [entries[0].id])
  }

  @Test(arguments: [false, true], [false, true])
  func startupScriptNoticeMatchesAvailableRecovery(scriptsUnreadable: Bool, registrationUnreadable: Bool) throws {
    let suite = "koecho-startup-scripts-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let unreadableScripts = Data("[".utf8)
    defaults.set(scriptsUnreadable ? unreadableScripts : Data("[]".utf8), forKey: SettingsKey.scripts.rawValue)
    if registrationUnreadable {
      defaults.set(123, forKey: SettingsKey.builtinScriptsRegistered.rawValue)
    } else {
      defaults.set(true, forKey: SettingsKey.builtinScriptsRegistered.rawValue)
    }

    let resetNotice = ["Scripts are protected until you reset them."]
    let skippedNotice = ["Koecho could not read the built-in script registration status and skipped automatic registration."]
    let expected: [String]
    switch (scriptsUnreadable, registrationUnreadable) {
    case (true, _): expected = resetNotice
    case (false, true): expected = skippedNotice
    case (false, false): expected = []
    }
    func startupSettings() -> KoechoCore.Settings {
      KoechoApp.makeInitialAppState(startupMode: .normal, normalDefaults: defaults).settings
    }
    func notices(for settings: KoechoCore.Settings) -> [String] {
      KoechoApp.loadFailureDescriptions(settingsFailures: settings.orderedLoadFailures, historyIsUnavailable: false)
    }

    let settings = startupSettings()
    #expect(notices(for: settings) == expected)
    #expect(settings.script.isScriptsProtected == scriptsUnreadable)
    #expect(settings.script.scripts.isEmpty)
    #expect(notices(for: startupSettings()) == (scriptsUnreadable ? resetNotice : []))

    if scriptsUnreadable {
      settings.script.scriptTimeout = 31
      #expect(defaults.data(forKey: SettingsKey.scripts.rawValue) == unreadableScripts)
      if registrationUnreadable {
        #expect(defaults.object(forKey: SettingsKey.builtinScriptsRegistered.rawValue) as? Int == 123)
      } else {
        #expect(defaults.object(forKey: SettingsKey.builtinScriptsRegistered.rawValue) as? Bool == true)
      }
      settings.script.resetScripts()
      #expect(defaults.data(forKey: SettingsKey.scripts.rawValue) == Data("[]".utf8))
      #expect(defaults.object(forKey: SettingsKey.builtinScriptsRegistered.rawValue) as? Bool == true)
      let reloaded = startupSettings()
      #expect(notices(for: reloaded).isEmpty)
      #expect(reloaded.script.scripts.isEmpty)
    }
  }

  @Test func normalStartupRetainsSettingsAndNormalization() throws {
    let suiteName = "koecho-startup-normal-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    defaults.setPersistentDomain([
      "scriptTimeout": "invalid-timeout",
      "voiceInputMode": "dictation",
      "voiceInputShortcut": Data([0xFF]),
      "audioInputDeviceUID": "normal-only-device",
    ], forName: suiteName)

    let state = KoechoApp.makeInitialAppState(startupMode: .normal, normalDefaults: defaults)
    #expect(state.settings.voiceInput.audioInputDeviceUID == "normal-only-device")
    #expect(state.settings.voiceInput.isVoiceInputEnabled)
    #expect(state.settings.loadFailures == [.scriptTimeout, .voiceInputShortcut])
    #expect(defaults.double(forKey: "scriptTimeout") == 30)
    #expect(defaults.string(forKey: "voiceInputMode") == "on")
    #expect(defaults.data(forKey: "voiceInputShortcut") == Data())
    state.settings.script.scriptTimeout = 19
    #expect(defaults.double(forKey: "scriptTimeout") == 19)
  }
}
