import AppKit
import Foundation
import KoechoCore
import Testing

@testable import KoechoPlatform

struct InputPanelStateTests {
  private static let composed = "caf\u{E9}"
  private static let decomposed = "cafe\u{301}"

  private func editorRestoring(_ input: String) throws -> InputPanelState {
    let round = UUID()
    let attempt = UUID()
    let script = Script(name: "Auto", scriptPath: "cat")
    var state = InputPanelState.closed
    for action: InputPanelState.Action in [
      .openWithHotkey(round),
      .confirm(id: attempt, target: .current, script: script, speechTarget: .textEditor),
      .finishConfirmStop(attempt),
      .collect(attempt, input),
      .finishAuto(attempt, output: nil),
    ] {
      state = try #require(advance(state, action))
    }
    return state
  }

  private func advance(_ state: InputPanelState, _ action: InputPanelState.Action)
    -> InputPanelState?
  {
    switch state.transition(action) {
    case .accepted: state
    case .advanced(let next): next
    case nil: nil
    }
  }

  private func restoredInput(_ state: InputPanelState?) -> String? {
    guard case .editing(let editor) = state else { return nil }
    return editor.restoredScriptInput
  }

  @Test(arguments: [(composed, decomposed), (decomposed, composed)])
  func restoredInputSurvivesOnlyByteIdenticalText(restored: String, canonicallyEqual: String) throws
  {
    let state = try editorRestoring(restored)
    #expect(restoredInput(state) == restored)

    #expect(restoredInput(advance(state, .discardRestoredInput(ifChangedTo: restored))) == restored)
    #expect(
      restoredInput(advance(state, .discardRestoredInput(ifChangedTo: canonicallyEqual))) == nil)
  }
}
