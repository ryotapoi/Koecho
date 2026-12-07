import AppKit
import KoechoCore
import KoechoPlatform
import SwiftUI
import os

@main
struct KoechoApp: App {
  static let isTesting = NSClassFromString("XCTestCase") != nil
  #if DEBUG
    private static let isHistoryUITest =
      ProcessInfo.processInfo.environment["KOECHO_HISTORY_UI_TEST"] == "1"
  #else
    private static let isHistoryUITest = false
  #endif
  private let logger = Logger(subsystem: Logger.koechoSubsystem, category: "App")
  // MenuBarExtra content can be recreated when presented; keep shared state in the App.
  @State private var appTermination = AppTermination()
  @State private var appState = makeInitialAppState()
  @State private var historyStore = makeInitialHistoryStore()
  private let foregroundApplications: ForegroundApplications?
  @State private var panelController: InputPanelController?
  @State private var hotkeyService: HotkeyService?
  @State private var didPurge = false
  @State private var didShowSettingsLoadAlert = false
  @State private var downloadedLocales: [LocaleItem] = []

  init() {
    self.init(
      previewEnvironmentValue: ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"],
      requestAccessibility: Self.requestAccessibility
    )
  }

  init(
    isTesting: Bool = isTesting,
    previewEnvironmentValue: String?,
    isHistoryUITest: Bool = isHistoryUITest,
    requestAccessibility: () -> Bool
  ) {
    foregroundApplications =
      !isTesting && previewEnvironmentValue != "1" && !isHistoryUITest
      ? ForegroundApplications() : nil
    guard !isTesting else { return }
    logger.info("Koecho launched")
    guard previewEnvironmentValue != "1", !isHistoryUITest else { return }
    let trusted = requestAccessibility()
    logger.info("Accessibility trusted: \(trusted)")
  }

  static func makeInitialAppState(
    isTesting: Bool = isTesting,
    normalDefaults: @autoclosure () -> UserDefaults = .standard,
    testingSuiteName: String? = nil
  ) -> AppState {
    let defaults: UserDefaults
    if isTesting {
      // Select the suite before Settings can read or normalize app preferences.
      // Never fall back to .standard if the isolated suite cannot be created.
      defaults = testingSuiteName.map { UserDefaults(suiteName: $0)! }
        ?? HostedTestDefaults.launch.defaults
    } else {
      defaults = normalDefaults()
    }
    return AppState(settings: Settings(defaults: defaults))
  }

  static func makeInitialHistoryStore(
    isTesting: Bool = isTesting,
    bundleIdentifier: @autoclosure () -> String = Bundle.main.bundleIdentifier!,
    applicationSupportURL: @autoclosure () -> URL = FileManager.default.urls(
      for: .applicationSupportDirectory, in: .userDomainMask
    ).first!,
    testingDirectoryURL: URL = FileManager.default.temporaryDirectory
      .appendingPathComponent("koecho-hosted-history-\(UUID().uuidString)")
  ) -> HistoryStore {
    guard !isTesting else { return HistoryStore(directoryURL: testingDirectoryURL) }
    let identifier = bundleIdentifier()
    let support = applicationSupportURL()
    // The historical name identifies migration eligibility, not the runtime identity.
    let legacyName = "com.ryotapoi.koecho"
    return HistoryStore(
      directoryURL: support.appendingPathComponent(identifier),
      legacyDirectoryURL: identifier.lowercased() == legacyName
        ? support.appendingPathComponent(legacyName) : nil
    )
  }

  private static func requestAccessibility() -> Bool {
    let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
    return AXIsProcessTrustedWithOptions(options)
  }

  var body: some Scene {
    MenuBarExtra("Koecho", image: "MenuBarIcon") {
      MenuBarContent(
        appState: appState,
        historyStore: historyStore,
        downloadedLocales: downloadedLocales,
        onOpenPanel: { ensurePanelController().showPanel() },
        onCancelInput: { ensurePanelController().cancelEntirePanel() },
        onSwitchLanguage: { newLocale in
          let controller = ensurePanelController()
          Task { @MainActor in await controller.selectLanguage(newLocale) }
        },
        onQuit: { appTermination.quit { NSApplication.shared.terminate(nil) } }
      )
    }
    .menuBarExtraStyle(.menu)
    .environment(appState)
    .onChange(of: appState.isInputPanelVisible, initial: true) {
      guard !Self.isTesting else { return }
      startHotkeyService()
      if !didPurge {
        didPurge = true
        historyStore.purge(settings: appState.settings.history)
      }
      presentSettingsLoadAlertIfNeeded()
    }
    .onChange(of: appState.settings.hotkey.hotkeyConfig) { _, newConfig in
      guard !Self.isTesting else { return }
      hotkeyService?.updateConfig(newConfig)
    }
    .onChange(of: appState.settings.voiceInput.speechAnalyzerLocale, initial: true) {
      guard !Self.isTesting else { return }
      Task { await refreshDownloadedLocales() }
    }
    .onChange(of: appState.settings.voiceInput.isVoiceInputEnabled) {
      guard !Self.isTesting else { return }
      Task { await refreshDownloadedLocales() }
    }

    Window("Settings", id: "settings") {
      SettingsView(
        appState: appState,
        historyStore: historyStore,
        onChangeRecognition: { await changeRecognition($0) },
        onSpeechLocalesChanged: { await refreshDownloadedLocales() }
      )
        .onDisappear { Task { await refreshDownloadedLocales() } }
    }
    .defaultSize(width: 780, height: 460)
  }

  private func startHotkeyService() {
    guard !Self.isHistoryUITest, hotkeyService == nil else { return }
    let service = HotkeyService(
      hotkeyConfig: appState.settings.hotkey.hotkeyConfig,
      isPanelVisible: { [appState] in appState.isInputPanelVisible },
      onSingleTap: { handleSingleTap() },
      onDoubleTap: { handleDoubleTap() }
    )
    service.start()
    hotkeyService = service
  }

  private func presentSettingsLoadAlertIfNeeded() {
    guard !Self.isTesting, !didShowSettingsLoadAlert else { return }
    let descriptions = Self.loadFailureDescriptions(
      settingsFailures: appState.settings.orderedLoadFailures,
      historyIsUnavailable: historyStore.isUnavailable
    )
    guard !descriptions.isEmpty else { return }

    didShowSettingsLoadAlert = true
    let alert = NSAlert()
    alert.messageText = String(localized: "Some data could not be loaded")
    alert.informativeText = descriptions.joined(separator: "\n")
    alert.addButton(withTitle: String(localized: "OK"))
    alert.runModal()
  }

  static func loadFailureDescriptions(
    settingsFailures: [SettingsLoadFailure],
    historyIsUnavailable: Bool
  ) -> [String] {
    var descriptions: [String] = []
    let defaultsRestored = settingsFailures.compactMap(defaultedSettingName).formatted(.list(type: .and))
    if !defaultsRestored.isEmpty {
      descriptions.append(String(
        localized: "Koecho restored the default values for \(defaultsRestored).",
        comment: "The placeholder lists the names of settings reset to their default values."
      ))
    }
    let unassignedShortcuts = settingsFailures.compactMap(unassignedShortcutName).formatted(.list(type: .and))
    if !unassignedShortcuts.isEmpty {
      descriptions.append(String(
        localized: "Koecho cleared the shortcut assignments for \(unassignedShortcuts). You can reassign them in Settings.",
        comment: "The placeholder lists the names of shortcuts whose assignments were cleared."
      ))
    }
    if settingsFailures.contains(.autoRunScriptId) {
      descriptions.append(String(localized: "Auto-run on Confirm was cleared. Choose a script again in the input panel."))
    }
    if settingsFailures.contains(.audioInputDeviceUID) {
      descriptions.append(String(localized: "Microphone was reset to System Default. Select a device in Settings."))
    } else if settingsFailures.contains(.audioInputDeviceName) {
      descriptions.append(String(localized: "The saved Microphone name was cleared. Select the device again in Settings to restore its name."))
    }
    let pausedLimits = settingsFailures.compactMap(historyLimitName).formatted(.list(type: .and))
    if !pausedLimits.isEmpty {
      descriptions.append(String(
        localized: "History cleanup is paused for \(pausedLimits) until you enter new values in History settings.",
        comment: "The placeholder lists the names of history settings temporarily suspended to avoid deleting entries."
      ))
    }
    if settingsFailures.contains(.scripts) {
      descriptions.append(String(localized: "Scripts are protected until you reset them."))
    }
    if settingsFailures.contains(.replacementRules) {
      descriptions.append(String(localized: "Replacement rules are protected until you reset them."))
    }
    if historyIsUnavailable {
      descriptions.append(String(localized: "History could not be loaded. It is protected, and new entries are not being recorded. Reset it from the History settings page to resume recording."))
    }
    return descriptions
  }

  private static func defaultedSettingName(_ failure: SettingsLoadFailure) -> String? {
    switch failure {
    case .scriptTimeout: String(localized: "Timeout in Script Settings")
    case .replacementAllShortcut: String(localized: .replaceAllShortcut)
    case .replacementShortcut: String(localized: "Replacement shortcut")
    case .nextReplacementCandidateShortcut: String(localized: .nextReplacementCandidate)
    case .previousReplacementCandidateShortcut: String(localized: .previousReplacementCandidate)
    case .isAutoReplacementEnabled: String(localized: "Auto-replace")
    case .pasteDelay: String(localized: "Clipboard restore delay (sec)")
    case .pinsApplicationAtInputStart: String(localized: "Paste into the app active when input starts")
    case .isHistoryEnabled: String(localized: "Enable History")
    case .hotkeyConfig:
      [String(localized: "Modifier Key"), String(localized: "Tap Mode")].formatted(.list(type: .and))
    case .isVolumeDuckingEnabled: String(localized: "Lower system volume while input panel is open")
    case .volumeDuckingLevel: String(localized: "Target volume")
    case .voiceInputMode: String(localized: "Enable voice input")
    case .speechAnalyzerLocale: String(localized: "Language")
    case .scripts, .replacementRules, .autoRunScriptId, .autoRunShortcut, .nextLanguageShortcut,
      .voiceInputShortcut, .historyMaxCount, .historyRetentionDays, .audioInputDeviceUID, .audioInputDeviceName:
      nil
    }
  }

  private static func unassignedShortcutName(_ failure: SettingsLoadFailure) -> String? {
    switch failure {
    case .autoRunShortcut: String(localized: "Auto-run cycle shortcut")
    case .nextLanguageShortcut: String(localized: "Switch to next language")
    case .voiceInputShortcut: String(localized: "Voice input shortcut")
    default: nil
    }
  }

  private static func historyLimitName(_ failure: SettingsLoadFailure) -> String? {
    switch failure {
    case .historyMaxCount: String(localized: "Max entries")
    case .historyRetentionDays: String(localized: "Retention days")
    default: nil
    }
  }

  private func ensurePanelController() -> InputPanelController {
    if let existing = panelController { return existing }
    let controller = InputPanelController(
      appState: appState,
      foregroundApplications: foregroundApplications ?? ForegroundApplications(),
      paster: appTermination.paster,
      historyStore: historyStore
    )
    controller.availableLocales = downloadedLocales
    panelController = controller
    return controller
  }

  private func handleSingleTap() {
    switch appState.settings.hotkey.hotkeyConfig.tapMode {
    case .singleToggle:
      togglePanel()
    case .doubleTapToShow:
      guard appState.isInputPanelVisible else { return }
      let controller = ensurePanelController()
      controller.confirm()
    }
  }

  private func handleDoubleTap() {
    let controller = ensurePanelController()
    if !appState.isInputPanelVisible {
      controller.showPanel()
    } else {
      controller.confirm()
    }
  }

  private func changeRecognition(_ change: InputPanelState.RecognitionChange) async {
    if let panelController {
      await panelController.changeRecognition(change)
    } else {
      appState.changeRecognition(change)
    }
  }

  private func refreshDownloadedLocales() async {
    let manager = SpeechAnalyzerLocaleManager()
    let items = await manager.refreshMenuLocales()
    downloadedLocales = items
    panelController?.availableLocales = items

    // Menu items carry AssetInventory-form identifiers, which can differ in
    // string form from the supportedLocales-form identifiers the Settings
    // Picker uses as tags. Only correct when no normalized match exists, so
    // a valid selection is never rewritten into the other identifier form.
    let current = appState.settings.voiceInput.speechAnalyzerLocale
    if manager.findNormalizedMatch(for: current, in: items) == nil,
      let corrected = manager.correctSelection(currentSelection: current, items: items)
    {
      await changeRecognition(.language(corrected))
    }
  }

  private func togglePanel() {
    let controller = ensurePanelController()

    if appState.isInputPanelVisible {
      controller.confirm()
    } else {
      controller.showPanel()
    }
  }
}
