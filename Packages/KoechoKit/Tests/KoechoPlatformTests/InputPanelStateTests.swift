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
    return editor.preservedConfirmationInput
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
      editing, .startManual(id: id, script: script, speechTarget: .textEditor)))
    let manual = try #require(advance(
      manualStopping, .finishManualStop(id, input: "text", context: .init())))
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
      id: UUID(), script: selected, speechTarget: .prompt)))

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

    #expect(restoredInput(advance(state, .discardPreservedConfirmationInput(ifChangedTo: restored))) == restored)
    #expect(
      restoredInput(advance(state, .discardPreservedConfirmationInput(ifChangedTo: canonicallyEqual))) == nil)
  }
}

extension InputPanelStateTests {
  private struct EditorSnapshot: Equatable {
    var round: UUID
    var prompt: Script?
    var restoredInput: String?
  }

  private struct ManualStartSnapshot: Equatable {
    var id: UUID
    var editor: EditorSnapshot
    var script: Script
    var speechTarget: InputPanelState.SpeechTarget
  }

  private struct ManualSnapshot: Equatable {
    var id: UUID
    var editor: EditorSnapshot
    var script: Script
    var input: String
    var context: [String]
  }

  private final class TestPasteTarget: NSRunningApplication, @unchecked Sendable {
    override var processIdentifier: pid_t { 100_001 }
  }

  private struct ConfirmationSnapshot: Equatable {
    var id: UUID
    var editor: EditorSnapshot
    var target: ObjectIdentifier
    var script: Script?
    var speechTarget: InputPanelState.SpeechTarget
  }

  private struct AutoSnapshot: Equatable {
    var id: UUID
    var round: UUID
    var prompt: Script?
    var target: ObjectIdentifier
    var script: Script
    var input: String
  }

  private struct PasteSnapshot: Equatable {
    var id: UUID
    var round: UUID
    var target: ObjectIdentifier
    var preservedRetryInput: String?
    var output: String
    var openRequested = false
  }

  private enum PanelSnapshot: Equatable {
    case closed
    case deferredOpen
    case editing(EditorSnapshot)
    case manualStopping(ManualStartSnapshot)
    case manual(ManualSnapshot)
    case stopping(ConfirmationSnapshot)
    case stopped(ConfirmationSnapshot)
    case auto(AutoSnapshot)
    case pasting(PasteSnapshot)
  }

  private enum Reception: Equatable {
    case rejected
    case accepted
    case advanced(PanelSnapshot)
  }

  private enum Probe: CaseIterable {
    case openWithHotkey, hotkeyDuringPaste, openDeferred
    case edit, markJapanese, deleteSpeech, discardWithoutText, discardSameText, discardChangedText
    case restorePlainScriptInput, restorePreservedScriptInput
    case selectScript, changeRecognition, noTarget, speak, deliverSpeech
    case showPrompt, showPromptForPlainScript, closePrompt
    case startPlain, startPrompted, startOtherPrompt, startBuiltin
    case finishManualStop, staleManualStop, finishManualUnchanged, finishManualChanged, failManual
    case staleManual, staleManualFailure
    case confirmPlain, confirmScripted, finishConfirmStop, staleConfirmStop
    case collect, collectEmpty, staleCollect, finishAuto, failAuto, staleAuto, staleAutoFailure
    case finishPaste, failPaste, stalePaste, stalePasteFailure, escape
  }

  private struct Scenario {
    var state: PanelSnapshot
    var path: [InputPanelState.Action]
  }

  private struct ReceptionTable {
    let round = UUID()
    let newRound = UUID()
    let id = UUID()
    let oldID = UUID()
    let target = TestPasteTarget()
    var targetID: ObjectIdentifier { ObjectIdentifier(target) }
    let plain = Script(name: "Plain", scriptPath: "cat")
    let prompted = Script(name: "Prompted", scriptPath: "cat", requiresPrompt: true)
    let otherPrompt = Script(name: "Other prompt", scriptPath: "cat", requiresPrompt: true)
    let builtin = Script.defaultBuiltins[0]
    let input = "user input"
    let output = "script output"
    let context = ScriptRunnerContext(selection: "selected", selectionStart: "2", selectionEnd: "10", prompt: "instruction")

    var actions: [InputPanelState.Action] {
      [
        .openWithHotkey(newRound), .hotkeyDuringPaste, .openDeferred(newRound),
        .edit, .markJapanese, .deleteSpeech,
        .discardPreservedConfirmationInput(ifChangedTo: nil), .discardPreservedConfirmationInput(ifChangedTo: input),
        .discardPreservedConfirmationInput(ifChangedTo: output),
        .restoreScriptInput(preserved: nil), .restoreScriptInput(preserved: input),
        .selectScript, .changeRecognition, .noTarget,
        .speak, .deliverSpeech, .showPrompt(prompted), .showPrompt(plain), .closePrompt,
        manualAction(plain), manualAction(prompted), manualAction(otherPrompt), manualAction(builtin),
        .finishManualStop(id, input: input, context: context), .finishManualStop(oldID, input: input, context: context),
        .finishManual(id, output: input), .finishManual(id, output: output), .finishManual(id, output: nil),
        .finishManual(oldID, output: output), .finishManual(oldID, output: nil),
        confirmAction(nil, .textEditor), confirmAction(plain, .prompt),
        .finishConfirmStop(id), .finishConfirmStop(oldID),
        .collect(id, input), .collect(id, ""), .collect(oldID, input),
        .finishAuto(id, output: output), .finishAuto(id, output: nil),
        .finishAuto(oldID, output: output), .finishAuto(oldID, output: nil),
        .finishPaste(id, succeeded: true), .finishPaste(id, succeeded: false),
        .finishPaste(oldID, succeeded: true), .finishPaste(oldID, succeeded: false), .escape,
      ]
    }

    func manualAction(_ script: Script) -> InputPanelState.Action {
      .startManual(id: id, script: script, speechTarget: .prompt)
    }

    func confirmAction(_ script: Script?, _ speechTarget: InputPanelState.SpeechTarget) -> InputPanelState.Action {
      .confirm(id: id, target: target, script: script, speechTarget: speechTarget)
    }

    var scenarios: [Scenario] {
      var rows = [Scenario(state: .closed, path: [])]
      let open: [InputPanelState.Action] = [.openWithHotkey(round)]
      let collect: [InputPanelState.Action] = [.finishConfirmStop(id), .collect(id, input)]
      let restore = open + [confirmAction(plain, .textEditor)] + collect + [.finishAuto(id, output: nil)]
      let plainPaste = open + [confirmAction(nil, .textEditor)] + collect
      rows.append(Scenario(
        state: .deferredOpen, path: plainPaste + [.hotkeyDuringPaste, .finishPaste(id, succeeded: true)]))

      for restoredInput in [nil, input] {
        for prompt in [nil, prompted] {
          let editor = EditorSnapshot(round: round, prompt: prompt, restoredInput: restoredInput)
          let path = (restoredInput == nil ? open : restore) + (prompt.map { [.showPrompt($0)] } ?? [])
          rows.append(Scenario(state: .editing(editor), path: path))

          let script = prompt ?? plain
          let manualPath = path + [manualAction(script)]
          rows.append(Scenario(
            state: .manualStopping(ManualStartSnapshot(id: id, editor: editor, script: script, speechTarget: .prompt)),
            path: manualPath))
          for collected in [input, "changed while stopping"] {
            let manual = ManualSnapshot(id: id, editor: editor, script: script, input: collected,
              context: InputPanelStateTests.contextFields(context))
            rows.append(Scenario(
              state: .manual(manual),
              path: manualPath + [.finishManualStop(id, input: collected, context: context)]))
          }

          for autoScript in [nil, plain] {
            let speechTarget: InputPanelState.SpeechTarget = prompt == nil ? .textEditor : .prompt
            let confirmation = ConfirmationSnapshot(
              id: id, editor: editor, target: targetID, script: autoScript, speechTarget: speechTarget)
            let confirmPath = path + [confirmAction(autoScript, speechTarget)]
            rows.append(Scenario(state: .stopping(confirmation), path: confirmPath))
            rows.append(Scenario(state: .stopped(confirmation), path: confirmPath + [.finishConfirmStop(id)]))
          }
        }
      }

      for prompt in [nil, prompted] {
        let promptPath: [InputPanelState.Action] = prompt.map { [.showPrompt($0)] } ?? []
        rows.append(Scenario(
          state: .auto(AutoSnapshot(id: id, round: round, prompt: prompt, target: targetID, script: plain, input: input)),
          path: open + promptPath + [confirmAction(plain, prompt == nil ? .textEditor : .prompt)] + collect))
      }
      let preservedPaste = restore + [confirmAction(nil, .textEditor)] + collect
      let scriptedPaste = open + [confirmAction(plain, .textEditor)] + collect + [.finishAuto(id, output: output)]
      for openRequested in [false, true] {
        let request: [InputPanelState.Action] = openRequested ? [.hotkeyDuringPaste] : []
        rows.append(Scenario(
          state: .pasting(PasteSnapshot(
            id: id, round: round, target: targetID, preservedRetryInput: nil, output: input, openRequested: openRequested)),
          path: plainPaste + request))
        rows.append(Scenario(
          state: .pasting(PasteSnapshot(
            id: id, round: round, target: targetID, preservedRetryInput: input, output: input, openRequested: openRequested)),
          path: preservedPaste + request))
        rows.append(Scenario(
          state: .pasting(PasteSnapshot(
            id: id, round: round, target: targetID, preservedRetryInput: input, output: output, openRequested: openRequested)),
          path: scriptedPaste + request))
      }
      return rows
    }

    func probe(_ action: InputPanelState.Action) -> Probe {
      switch action {
      case .openWithHotkey: .openWithHotkey
      case .hotkeyDuringPaste: .hotkeyDuringPaste
      case .openDeferred: .openDeferred
      case .edit: .edit
      case .markJapanese: .markJapanese
      case .deleteSpeech: .deleteSpeech
      case .discardPreservedConfirmationInput(nil): .discardWithoutText
      case .discardPreservedConfirmationInput(input): .discardSameText
      case .discardPreservedConfirmationInput: .discardChangedText
      case .restoreScriptInput(nil): .restorePlainScriptInput
      case .restoreScriptInput: .restorePreservedScriptInput
      case .selectScript: .selectScript
      case .changeRecognition: .changeRecognition
      case .noTarget: .noTarget
      case .speak: .speak
      case .deliverSpeech: .deliverSpeech
      case .showPrompt(prompted): .showPrompt
      case .showPrompt: .showPromptForPlainScript
      case .closePrompt: .closePrompt
      case .startManual(_, plain, _): .startPlain
      case .startManual(_, prompted, _): .startPrompted
      case .startManual(_, builtin, _): .startBuiltin
      case .startManual: .startOtherPrompt
      case .finishManualStop(id, _, _): .finishManualStop
      case .finishManualStop: .staleManualStop
      case .finishManual(id, input): .finishManualUnchanged
      case .finishManual(id, nil): .failManual
      case .finishManual(id, _): .finishManualChanged
      case .finishManual(_, nil): .staleManualFailure
      case .finishManual: .staleManual
      case .confirm(_, _, nil, _): .confirmPlain
      case .confirm: .confirmScripted
      case .finishConfirmStop(id): .finishConfirmStop
      case .finishConfirmStop: .staleConfirmStop
      case .collect(id, ""): .collectEmpty
      case .collect(id, _): .collect
      case .collect: .staleCollect
      case .finishAuto(id, nil): .failAuto
      case .finishAuto(id, _): .finishAuto
      case .finishAuto(_, nil): .staleAutoFailure
      case .finishAuto: .staleAuto
      case .finishPaste(id, true): .finishPaste
      case .finishPaste(id, false): .failPaste
      case .finishPaste(_, true): .stalePaste
      case .finishPaste(_, false): .stalePasteFailure
      case .escape: .escape
      }
    }

    func reception(in state: PanelSnapshot) -> [Probe: Reception] {
      switch state {
      case .closed:
        return [
          .openWithHotkey: .advanced(.editing(EditorSnapshot(round: newRound))),
          .selectScript: .accepted, .changeRecognition: .accepted,
        ]
      case .deferredOpen:
        return [
          .openDeferred: .advanced(.editing(EditorSnapshot(round: newRound))),
          .selectScript: .accepted, .changeRecognition: .accepted,
        ]
      case .editing(let editor):
        return editingReception(editor)
      case .manualStopping(let start):
        return [
          .finishManualStop: .advanced(.manual(ManualSnapshot(
            id: id, editor: start.editor, script: start.script, input: input,
            context: InputPanelStateTests.contextFields(context)))),
          .deliverSpeech: .accepted, .escape: .advanced(.closed),
        ]
      case .manual(let job):
        var failed = job.editor
        if job.editor.restoredInput != job.input { failed.restoredInput = nil }
        return [
          .finishManualUnchanged: .advanced(.editing(EditorSnapshot(
            round: job.editor.round, restoredInput: input))),
          .finishManualChanged: .advanced(.editing(EditorSnapshot(round: job.editor.round, restoredInput: output))),
          .failManual: .advanced(.editing(failed)),
          .escape: .advanced(.closed),
        ]
      case .stopping(let attempt):
        var accepted: [Probe: Reception] = [
          .finishConfirmStop: .advanced(.stopped(attempt)),
          .deliverSpeech: .accepted, .escape: .advanced(.closed),
        ]
        if attempt.script == nil { accepted[.speak] = .accepted }
        return accepted
      case .stopped(let attempt):
        let collected: PanelSnapshot
        if let script = attempt.script {
          collected = .auto(AutoSnapshot(id: id, round: attempt.editor.round, prompt: attempt.editor.prompt,
            target: attempt.target, script: script, input: input))
        } else {
          let preserved = attempt.editor.restoredInput == input ? input : nil
          collected = .pasting(PasteSnapshot(id: id, round: attempt.editor.round, target: attempt.target,
            preservedRetryInput: preserved, output: input))
        }
        return [.collect: .advanced(collected), .collectEmpty: .advanced(.closed), .escape: .advanced(.closed)]
      case .auto(let job):
        return [
          .finishAuto: .advanced(.pasting(PasteSnapshot(
            id: id, round: job.round, target: job.target, preservedRetryInput: job.input, output: output))),
          .failAuto: .advanced(.editing(EditorSnapshot(round: job.round, prompt: job.prompt, restoredInput: job.input))),
          .escape: .advanced(.closed),
        ]
      case .pasting(let paste):
        var accepted: [Probe: Reception] = [
          .finishPaste: .advanced(paste.openRequested ? .deferredOpen : .closed),
          .failPaste: .advanced(.editing(EditorSnapshot(round: paste.round, restoredInput: paste.preservedRetryInput))),
        ]
        if !paste.openRequested {
          var requested = paste
          requested.openRequested = true
          accepted[.hotkeyDuringPaste] = .advanced(.pasting(requested))
        }
        return accepted
      }
    }

    private func editingReception(_ editor: EditorSnapshot) -> [Probe: Reception] {
      let withoutPrompt = EditorSnapshot(round: editor.round, restoredInput: editor.restoredInput)
      let withoutRestoredInput = EditorSnapshot(round: editor.round, prompt: editor.prompt)
      let discard: Reception = editor.restoredInput == nil ? .accepted : .advanced(.editing(withoutRestoredInput))
      func manual(_ script: Script) -> Reception {
        .advanced(.manualStopping(ManualStartSnapshot(id: id, editor: editor, script: script, speechTarget: .prompt)))
      }
      var accepted: [Probe: Reception] = [
        .edit: .accepted, .markJapanese: .accepted, .deleteSpeech: .accepted,
        .selectScript: .accepted, .changeRecognition: .accepted, .noTarget: .accepted,
        .speak: .accepted, .deliverSpeech: .accepted,
        .discardSameText: .accepted, .discardWithoutText: discard, .discardChangedText: discard,
        .confirmPlain: .advanced(.stopping(ConfirmationSnapshot(
          id: id, editor: editor, target: targetID, script: nil, speechTarget: .textEditor))),
        .confirmScripted: .advanced(.stopping(ConfirmationSnapshot(
          id: id, editor: editor, target: targetID, script: plain, speechTarget: .prompt))),
        .startPrompted: manual(prompted),
        .escape: .advanced(editor.prompt == nil ? .closed : .editing(withoutPrompt)),
      ]
      if editor.prompt == nil {
        accepted[.restorePlainScriptInput] = .advanced(.editing(EditorSnapshot(round: editor.round)))
        accepted[.restorePreservedScriptInput] = .advanced(.editing(EditorSnapshot(
          round: editor.round, restoredInput: input)))
        accepted[.showPrompt] = .advanced(.editing(EditorSnapshot(
          round: editor.round, prompt: prompted, restoredInput: editor.restoredInput)))
        accepted[.startPlain] = manual(plain)
        accepted[.startOtherPrompt] = manual(otherPrompt)
      } else {
        accepted[.closePrompt] = .advanced(.editing(withoutPrompt))
      }
      return accepted
    }
  }

  private static func contextFields(_ context: ScriptRunnerContext) -> [String] {
    [context.selection, context.selectionStart, context.selectionEnd, context.prompt]
  }

  private func snapshot(_ state: InputPanelState) -> PanelSnapshot {
    func editor(_ value: InputPanelState.Editor) -> EditorSnapshot {
      EditorSnapshot(round: value.round.id, prompt: value.round.prompt, restoredInput: value.preservedConfirmationInput)
    }
    func manual(_ job: InputPanelState.Manual) -> ManualSnapshot {
      ManualSnapshot(id: job.id, editor: editor(job.editor), script: job.script, input: job.input,
        context: Self.contextFields(job.context))
    }
    func confirmation(_ attempt: InputPanelState.Confirmation) -> ConfirmationSnapshot {
      ConfirmationSnapshot(id: attempt.id, editor: editor(attempt.editor), target: ObjectIdentifier(attempt.target),
        script: attempt.script, speechTarget: attempt.speechTarget)
    }
    switch state {
    case .closed: return .closed
    case .deferredOpen: return .deferredOpen
    case .editing(let value): return .editing(editor(value))
    case .manualStopping(let start):
      return .manualStopping(ManualStartSnapshot(
        id: start.id, editor: editor(start.editor), script: start.script, speechTarget: start.speechTarget))
    case .manual(let job): return .manual(manual(job))
    case .stopping(let attempt): return .stopping(confirmation(attempt))
    case .stopped(let attempt): return .stopped(confirmation(attempt))
    case .auto(let job):
      return .auto(AutoSnapshot(id: job.id, round: job.round.id, prompt: job.round.prompt,
        target: ObjectIdentifier(job.target), script: job.script, input: job.input))
    case .pasting(let paste):
      let input: String?
      switch paste.body {
      case .plain: input = nil
      case .preserved(let original), .scripted(let original, _): input = original
      }
      return .pasting(PasteSnapshot(id: paste.id, round: paste.roundID, target: ObjectIdentifier(paste.target),
        preservedRetryInput: input, output: paste.output, openRequested: paste.openRequested))
    }
  }

  @Test
  func allStatesReceiveOnlyTheSpecifiedActions() {
    let table = ReceptionTable()
    let actions = table.actions
    #expect(Set(actions.map(table.probe)) == Set(Probe.allCases))
    #expect(actions.count == Probe.allCases.count)
    for row in table.scenarios {
      var state: InputPanelState? = .closed
      for step in row.path {
        state = state.flatMap { advance($0, step) }
      }
      guard let state, snapshot(state) == row.state else {
        Issue.record("Expected to reach \(row.state). Reached \(String(describing: state.map(snapshot))).")
        continue
      }
      let reception = table.reception(in: row.state)
      for action in actions {
        let actual: Reception
        switch state.transition(action) {
        case nil: actual = .rejected
        case .accepted: actual = .accepted
        case .advanced(let next): actual = .advanced(snapshot(next))
        }
        let probe = table.probe(action)
        let expected = reception[probe] ?? .rejected
        #expect(actual == expected, "\(probe) in \(row.state)")
      }
    }
  }
}
