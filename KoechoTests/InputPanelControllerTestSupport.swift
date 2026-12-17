import AppKit
import Foundation
import KoechoCore
import KoechoPlatform

@testable import Koecho

/// Holds an InputPanelController and its collaborators for one test,
/// and closes the panel when the test finishes.
@MainActor
final class TestContext {
  let controller: InputPanelController
  let appState: AppState
  let paster: MockPaster
  let foreground: MockForegroundApplications
  let historyStore: HistoryStore

  init(
    controller: InputPanelController,
    appState: AppState,
    paster: MockPaster,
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

@MainActor
func makeController(
  paster: MockPaster? = nil,
  foreground: MockForegroundApplications = MockForegroundApplications(),
  selectedTextReader: (any SelectedTextReading)? = nil,
  makeEngine: (() -> any VoiceInputEngine)? = nil,
  ducker: MockVolumeDucker? = nil,
  makeScriptRunner: (() -> ScriptRunner)? = nil
) -> TestContext {
  let p = paster ?? MockPaster()
  let d = ducker ?? MockVolumeDucker()
  let appState = makeTestAppState()
  // Default to a mock returning nil so tests don't pick up whatever text is
  // actually selected on the machine running them.
  let reader: any SelectedTextReading = selectedTextReader ?? MockSelectedTextReader()
  let dir = FileManager.default.temporaryDirectory
    .appendingPathComponent("koecho-test-\(UUID().uuidString)")
  let historyStore = HistoryStore(directoryURL: dir)
  let controller = InputPanelController(
    appState: appState,
    foregroundApplications: foreground.monitor,
    selectedTextReader: reader,
    paster: p,
    makeScriptRunner: makeScriptRunner ?? {
      ScriptRunner(timeout: appState.settings.script.scriptTimeout)
    },
    makeEngine: makeEngine ?? { MockVoiceInputEngine() },
    historyStore: historyStore,
    ducker: d
  ) { $0.center() }
  return TestContext(
    controller: controller,
    appState: appState,
    paster: p,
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
