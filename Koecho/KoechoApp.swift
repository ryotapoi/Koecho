import AppKit
import KoechoCore
import KoechoPlatform
import SwiftUI
import os

@main
struct KoechoApp: App {
  nonisolated enum StartupMode {
    case normal
    case hostedTest
    case preview(suiteName: String, historyDirectory: URL)

    static let current: Self = {
      let mode = Self(
        isTesting: NSClassFromString("XCTestCase") != nil,
        previewEnvironmentValue: ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"]
      )
      if case .preview = mode {
        atexit {
          guard case .preview(let suiteName, _) = KoechoApp.StartupMode.current else { return }
          UserDefaults(suiteName: suiteName)!.removePersistentDomain(forName: suiteName)
        }
      }
      return mode
    }()

    init(isTesting: Bool, previewEnvironmentValue: String?) {
      if isTesting {
        self = .hostedTest
      } else if previewEnvironmentValue == "1" {
        let launchID = UUID().uuidString
        let temporaryDirectory = FileManager.default.temporaryDirectory
        self = .preview(
          suiteName:
            temporaryDirectory
            .appendingPathComponent("com.ryotapoi.Koecho.preview-\(launchID)").path,
          historyDirectory:
            temporaryDirectory
            .appendingPathComponent("koecho-preview-history-\(launchID)")
        )
      } else {
        self = .normal
      }
    }
  }

  static var isTesting: Bool {
    if case .hostedTest = StartupMode.current { return true }
    return false
  }
  #if DEBUG
    private static let isHistoryUITest =
      ProcessInfo.processInfo.environment["KOECHO_HISTORY_UI_TEST"] == "1"
  #else
    private static let isHistoryUITest = false
  #endif
  private let logger = Logger(subsystem: Logger.koechoSubsystem, category: "App")
  // MenuBarExtra content can be recreated when presented; keep shared state in the App.
  @NSApplicationDelegateAdaptor private var appTermination: AppTermination
  @State private var appState = makeInitialAppState()
  @State private var historyStore = makeInitialHistoryStore()
  private let foregroundApplications: ForegroundApplications?
  @State private var panelController: InputPanelController?
  @State private var hotkeyService: HotkeyService?
  @State private var didShowSettingsLoadAlert = false
  @State private var inputPanelLanguages: InputPanelLanguages

  init() {
    self.init(requestAccessibility: Self.requestAccessibility)
  }

  init(
    startupMode: StartupMode = .current,
    isHistoryUITest: Bool = isHistoryUITest,
    requestAccessibility: () -> Bool
  ) {
    _inputPanelLanguages = State(initialValue: Self.makeInputPanelLanguages(startupMode: startupMode))
    let requestsAccessibility =
      switch startupMode {
      case .normal: !isHistoryUITest
      case .hostedTest, .preview: false
      }
    foregroundApplications = requestsAccessibility ? ForegroundApplications() : nil
    if case .hostedTest = startupMode { return }
    logger.info("Koecho launched")
    guard requestsAccessibility else { return }
    let trusted = requestAccessibility()
    logger.info("Accessibility trusted: \(trusted)")
  }

  private static func makeInputPanelLanguages(startupMode: StartupMode) -> InputPanelLanguages {
    guard case .normal = startupMode, let identifier = Bundle.main.bundleIdentifier else {
      return InputPanelLanguages()
    }
    let directory = URL.applicationSupportDirectory.appending(path: identifier)
    let haas = HaasModelInstallation(applicationSupportDirectory: directory)
    return InputPanelLanguages(manager: SpeechAnalyzerLocaleManager(haas: haas))
  }

  static func makeInitialAppState(
    startupMode: StartupMode = .current,
    normalDefaults: @autoclosure () -> UserDefaults = .standard,
    testingDefaults: UserDefaults? = nil
  ) -> AppState {
    let defaults: UserDefaults
    switch startupMode {
    case .hostedTest:
      defaults = testingDefaults ?? HostedTestDefaults.launch.defaults
    case .preview(let suiteName, _):
      defaults = UserDefaults(suiteName: suiteName)!
    case .normal:
      defaults = normalDefaults()
    }
    return AppState(settings: Settings(defaults: defaults))
  }

  static func makeInitialHistoryStore(
    startupMode: StartupMode = .current,
    bundleIdentifier: @autoclosure () -> String = Bundle.main.bundleIdentifier!,
    applicationSupportURL: @autoclosure () -> URL = FileManager.default.urls(
      for: .applicationSupportDirectory, in: .userDomainMask
    ).first!,
    testingDirectoryURL: @autoclosure () -> URL = FileManager.default.temporaryDirectory
      .appendingPathComponent("koecho-hosted-history-\(UUID().uuidString)")
  ) -> HistoryStore {
    switch startupMode {
    case .hostedTest: return HistoryStore(directoryURL: testingDirectoryURL())
    case .preview(_, let directory): return HistoryStore(directoryURL: directory)
    case .normal: break
    }
    let identifier = bundleIdentifier()
    let support = applicationSupportURL()
    let legacyMigrationDirectoryName = "com.ryotapoi.koecho"
    return HistoryStore(
      directoryURL: support.appendingPathComponent(identifier),
      legacyDirectoryURL: identifier.lowercased() == legacyMigrationDirectoryName
        ? support.appendingPathComponent(legacyMigrationDirectoryName) : nil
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
        languages: inputPanelLanguages,
        onOpenPanel: { ensurePanelController().showPanel() },
        onCancelInput: { ensurePanelController().cancelEntirePanel() },
        onSwitchLanguage: { newLocale in
          let controller = ensurePanelController()
          Task { @MainActor in await controller.selectLanguage(newLocale) }
        },
        onQuit: { NSApplication.shared.terminate(nil) }
      )
    }
    .menuBarExtraStyle(.menu)
    .environment(appState)
    .onChange(of: ObjectIdentifier(historyStore), initial: true) {
      guard !Self.isTesting else { return }
      historyStore.purge(settings: appState.settings.history)
    }
    .onChange(of: appState.isInputPanelVisible, initial: true) {
      guard !Self.isTesting else { return }
      startHotkeyService()
      presentSettingsLoadAlertIfNeeded()
    }
    .onChange(of: appState.settings.hotkey.hotkeyConfig) { _, newConfig in
      guard !Self.isTesting else { return }
      hotkeyService?.updateConfig(newConfig)
    }
    .onChange(of: ObjectIdentifier(inputPanelLanguages), initial: true) {
      guard !Self.isTesting else { return }
      Task {
        await Self.loadRecognitionLanguagesOnStartup(
          appState: appState, languages: inputPanelLanguages, panelController: { panelController })
      }
    }

    Window("Settings", id: "settings") {
      SettingsView(
        appState: appState,
        historyStore: historyStore,
        onChangeRecognition: { change in
          await Self.changeRecognition(
            change, appState: appState, panelController: panelController,
            languages: inputPanelLanguages)
        },
        languages: inputPanelLanguages
      )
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
    settingsFailures: [SettingsKey],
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
    } else if settingsFailures.contains(.builtinScriptsRegistered) {
      descriptions.append(String(localized: "Koecho could not read the built-in script registration status and skipped automatic registration."))
    }
    if settingsFailures.contains(.replacementRules) {
      descriptions.append(String(localized: "Replacement rules are protected until you reset them."))
    }
    if historyIsUnavailable {
      descriptions.append(String(localized: "History could not be loaded. It is protected, and new entries are not being recorded. Reset it from the History settings page to resume recording."))
    }
    return descriptions
  }

  private static func defaultedSettingName(_ failure: SettingsKey) -> String? {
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
    case .isVolumeDuckingEnabled: String(localized: "Lower system volume when voice input is on")
    case .volumeDuckingLevel: String(localized: "Target volume")
    case .keepsVolumeWhileMicrophoneInUse: String(localized: "Don't lower while another app uses a microphone")
    case .headsetDucking: String(localized: "When a Bluetooth headset is both microphone and output")
    case .voiceInputMode: String(localized: "Enable voice input")
    case .speechAnalyzerLocale: String(localized: "Language")
    case .haasLookahead: String(localized: "Haas Lookahead")
    case .scripts, .builtinScriptsRegistered, .replacementRules, .autoRunScriptId, .autoRunShortcut, .nextLanguageShortcut,
      .voiceInputShortcut, .historyMaxCount, .historyRetentionDays, .audioInputDeviceUID, .audioInputDeviceName:
      nil
    }
  }

  private static func unassignedShortcutName(_ failure: SettingsKey) -> String? {
    switch failure {
    case .autoRunShortcut: String(localized: "Auto-run cycle shortcut")
    case .nextLanguageShortcut: String(localized: "Switch to next language")
    case .voiceInputShortcut: String(localized: "Voice input shortcut")
    default: nil
    }
  }

  private static func historyLimitName(_ failure: SettingsKey) -> String? {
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
      historyStore: historyStore,
      languages: inputPanelLanguages
    ) { panel in
      if Self.shouldCenterInputPanel(registerAutosaveName: { panel.setFrameAutosaveName($0) }) {
        panel.center()
      }
    }
    panelController = controller
    appTermination.finishPanel = controller.finishBeforeQuit
    return controller
  }

  static func shouldCenterInputPanel(
    isTesting: Bool = isTesting,
    registerAutosaveName: (NSWindow.FrameAutosaveName) -> Void,
    normalDefaults: @autoclosure () -> UserDefaults = .standard
  ) -> Bool {
    guard !isTesting else { return true }
    let name = "InputPanel"
    registerAutosaveName(name)
    return normalDefaults().string(forKey: "NSWindow Frame \(name)") == nil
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

  static func changeRecognition(
    _ change: InputPanelState.RecognitionChange,
    appState: AppState, panelController: InputPanelController?,
    languages: InputPanelLanguages
  ) async {
    if let panelController {
      await panelController.changeRecognition(change)
    } else if appState.changeRecognition(change) {
      await languages.refresh(voiceInput: appState.settings.voiceInput) { corrected in
        appState.changeRecognition(.language(corrected))
      }
    }
  }

  static func loadRecognitionLanguagesOnStartup(
    appState: AppState, languages: InputPanelLanguages,
    panelController: @MainActor () -> InputPanelController?
  ) async {
    await languages.refresh(voiceInput: appState.settings.voiceInput) { corrected in
      if let panelController = panelController() {
        await panelController.changeRecognition(.language(corrected))
      } else {
        appState.changeRecognition(.language(corrected))
      }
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
