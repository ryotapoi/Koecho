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

  @Test
  func actionAvailabilityTracksEditingConfirmationAndScriptExecution() throws {
    let id = UUID()
    let script = Script(name: "Script", scriptPath: "cat")
    let editing = try #require(advance(.closed, .openWithHotkey(UUID())))
    let stopping = try #require(advance(
      editing, .confirm(id: id, target: .current, script: nil, speechTarget: .textEditor)))
    let stopped = try #require(advance(stopping, .finishConfirmStop(id)))
    let pasting = try #require(advance(stopped, .collect(id, "text")))
    let manualStopping = try #require(advance(
      editing, .startManual(id: id, script: script, input: "text", context: .init())))
    let manual = try #require(advance(manualStopping, .finishManualStop(id)))
    let autoStopping = try #require(advance(
      editing, .confirm(id: id, target: .current, script: script, speechTarget: .textEditor)))
    let autoStopped = try #require(advance(autoStopping, .finishConfirmStop(id)))
    let auto = try #require(advance(autoStopped, .collect(id, "text")))

    typealias Action = KeyPath<InputPanelState.AvailableActions, Bool>
    let common: Set<Action> = [\.recognitionDisabled, \.pasteTargetPinDisabled, \.autoRunSelectionDisabled]
    let confirming: Set<Action> = [\.confirmationDisabled, \.showsConfirmationProgress,
      \.scriptStripDisabled, \.promptExecutionDisabled, \.promptSubmissionDisabled]
    let running: Set<Action> = [\.confirmationDisabled, \.undoScriptDisabled,
      \.promptExecutionDisabled, \.promptCancellationDisabled]
    let phases: [(String, InputPanelState, Set<Action>, Bool)] = [
      ("closed", .closed, [\.pasteTargetPinDisabled], false),
      ("deferred", .deferredOpen, [\.pasteTargetPinDisabled], false),
      ("editing", editing, [], false),
      ("stopping", stopping, common.union(confirming), false),
      ("stopped", stopped, common.union(confirming), false),
      ("pasting", pasting, common.union(confirming), false),
      ("manual stopping", manualStopping, common.union(running), true),
      ("manual", manual, common.union(running), true),
      ("auto stopping", autoStopping, common.union(confirming).union(running), true),
      ("auto stopped", autoStopped, common.union(confirming).union(running), true),
      ("auto", auto, common.union(confirming).union(running), true),
    ]
    let observed = common.union(confirming).union(running)
    for (phase, state, expected, scriptDisabled) in phases {
      let actions = state.availableActions(hasUndoScript: true, hasAutoRunScripts: true)
      let active = Set(observed.filter { actions[keyPath: $0] })
      #expect(active == expected, "\(phase)")
      #expect(actions.showsUndoScript, "\(phase)")
      #expect(actions.scriptAction(for: script.id).executionDisabled == scriptDisabled, "\(phase)")
      #expect(actions.scriptReorderingEnabled == !scriptDisabled, "\(phase)")
    }
  }

  @Test
  func stoppingSpeechWithoutAnAutoRunScriptDisablesRecognitionChanges() throws {
    let editing = try #require(advance(.closed, .openWithHotkey(UUID())))
    let stopping = try #require(advance(
      editing, .confirm(id: UUID(), target: .current, script: nil, speechTarget: .textEditor)))

    #expect(!editing.availableActions().recognitionDisabled)
    #expect(stopping.availableActions().recognitionDisabled)
  }

  @Test
  func promptKeepsItsSelectedScriptButtonEnabled() throws {
    let selected = Script(name: "Selected", scriptPath: "cat", requiresPrompt: true)
    let other = Script(name: "Other", scriptPath: "cat")
    let editing = try #require(advance(.closed, .openWithHotkey(UUID())))
    let prompting = try #require(advance(editing, .showPrompt(selected)))
    let running = try #require(advance(prompting, .startManual(
      id: UUID(), script: selected, input: "text", context: .init())))

    let actions = prompting.availableActions()
    #expect(actions.undoScriptDisabled)
    #expect(!actions.showsUndoScript)
    #expect(!actions.hasAutoRunScripts)
    #expect(actions.autoRunSelectionDisabled)
    #expect(!actions.scriptReorderingEnabled)
    #expect(!actions.scriptAction(for: selected.id).executionDisabled)
    #expect(actions.scriptAction(for: other.id).executionDisabled)
    #expect(!actions.promptExecutionDisabled)
    #expect(!actions.promptCancellationDisabled)
    #expect(running.availableActions().scriptAction(for: selected.id).executionDisabled)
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
