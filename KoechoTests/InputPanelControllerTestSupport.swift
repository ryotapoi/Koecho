import AppKit
import Foundation
import KoechoCore

@testable import Koecho
@testable import KoechoPlatform

@MainActor
final class ControllerTestContext<PasteDriver: Pasting> {
  let controller: InputPanelController
  let appState: AppState
  let paster: PasteDriver
  let foreground: MockForegroundApplications
  let historyStore: HistoryStore

  init(
    controller: InputPanelController,
    appState: AppState,
    paster: PasteDriver,
    foreground: MockForegroundApplications,
    historyStore: HistoryStore
  ) {
    self.controller = controller
    self.appState = appState
    self.paster = paster
    self.foreground = foreground
    self.historyStore = historyStore
  }

  isolated deinit {
    controller.panel.orderOut(nil)
  }
}

typealias TestContext = ControllerTestContext<MockPaster>

@MainActor
func makeController<PasteDriver: Pasting>(
  paster: PasteDriver = MockPaster(),
  foreground: MockForegroundApplications = MockForegroundApplications(),
  selectedTextReader: (any SelectedTextReading)? = nil,
  makeEngine: (() -> any VoiceInputEngine)? = nil,
  ducker: MockVolumeDucker? = nil,
  makeScriptRunner: (() -> ScriptRunner)? = nil,
  appState: AppState = makeTestAppState(),
  languages: InputPanelLanguages? = nil,
  makeRecognitionEngine: InputPanelController.VoiceEngineFactory? = nil,
  historyDirectory: URL? = nil
) -> ControllerTestContext<PasteDriver> {
  let d = ducker ?? MockVolumeDucker()
  let reader: any SelectedTextReading = selectedTextReader ?? MockSelectedTextReader()
  let dir =
    historyDirectory
    ?? FileManager.default.temporaryDirectory
    .appendingPathComponent("koecho-test-\(UUID().uuidString)")
  let historyStore = HistoryStore(directoryURL: dir)
  let controller = InputPanelController(
    appState: appState,
    foregroundApplications: foreground.monitor,
    selectedTextReader: reader,
    paster: paster,
    makeScriptRunner: makeScriptRunner ?? {
      ScriptRunner(timeout: appState.settings.script.scriptTimeout)
    },
    makeEngine: makeRecognitionEngine ?? { _, _, _, _ in makeEngine?() ?? MockVoiceInputEngine() },
    historyStore: historyStore,
    ducker: d,
    languages: languages ?? testInputPanelLanguages(),
    makePanel: TestInputPanel.init(contentRect:)
  ) { $0.center() }
  return ControllerTestContext(
    controller: controller,
    appState: appState,
    paster: paster,
    foreground: foreground,
    historyStore: historyStore
  )
}

@MainActor
func findVoiceInputTextView(in controller: InputPanelController) -> VoiceInputTextView? {
  func find(in view: NSView) -> VoiceInputTextView? {
    if let textView = view as? VoiceInputTextView { return textView }
    for subview in view.subviews {
      if let found = find(in: subview) { return found }
    }
    return nil
  }
  return controller.panel.contentView.flatMap { find(in: $0) }
}

@MainActor
func testInputPanelLanguages(
  reserved: [String] = []
) -> InputPanelLanguages {
  let initial = reserved.map {
    LocaleItem(
      identifier: $0, displayName: $0,
      normalizedKey: SpeechLocale.normalizationKey($0), isReserved: true)
  }
  return InputPanelLanguages(
    manager: SpeechAnalyzerLocaleManager(
      verificationCache: SpeechModelVerificationCache(),
      dependencies: .init(
        supportedLocales: { reserved.map(Locale.init(identifier:)) },
        reservedLocales: { reserved.map(Locale.init(identifier:)) },
        release: { _ in false },
        installationRequest: { _ in nil }
      ),
      initialReservations: initial
    )
  )
}
