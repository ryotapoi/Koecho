import SwiftParser

func checkFormalLinkFixtures() throws -> [String] {
  let swift = Parser.parse(source: """
    struct InputPanelState {
      enum Action { case open, close }
      func transition(_ action: Action) {}
    }
    extension InputPanelState {
      func show() {}
    }
    struct VoiceSessionState {
      enum Action { case open }
      func transition(_ action: Action) {}
      func show() {}
    }
    struct Other {
      func hidden() {}
    }
    """)
  let voice = #"""
    PanelStep == Open \/ Close
         \/ \E x \in {1, 2}, y \in BOOLEAN :
              Open(x, y)
         \* \/ Ignored
    RecognizerStep ==
      \/ \E x \in {1, 2} : Listen(x)
    Next == PanelStep \/ RecognizerStep
    Spec == Next
    """#
  let models = try ["VoiceInput": formalNextActions(voice, model: "VoiceInput")]
  let header = "model\taction\tswift\tevents\n"
  let open = "VoiceInput\tOpen\tInputPanelState.show\tInputPanelState.open\n"
  let close = "VoiceInput\tClose\tInputPanelState\t-\n"
  let listen = "VoiceInput\tListen\tVoiceSessionState.show\tVoiceSessionState.open\n"
  let valid = header + open + close + listen
  let cases: [(String, String, [String])] = [
    ("valid without every panel event", valid, []),
    ("unknown type", valid.replacing("InputPanelState\t-", with: "NoType\t-"),
      ["links.tsv:3: unknown Swift declaration NoType"]),
    ("unknown function", valid.replacing("InputPanelState.show", with: "InputPanelState.absent"),
      ["links.tsv:2: unknown Swift declaration InputPanelState.absent"]),
    ("wrong owner", valid.replacing("InputPanelState.show", with: "InputPanelState.hidden"),
      ["links.tsv:2: unknown Swift declaration InputPanelState.hidden"]),
    ("missing panel action", header + open + listen, ["links.tsv: missing action VoiceInput.Close"]),
    ("missing recognizer action", header + open.replacing("InputPanelState.open", with: "VoiceSessionState.open") + close,
      ["links.tsv: missing action VoiceInput.Listen"]),
    ("unknown action", valid + "VoiceInput\tSpeak\t-\t-\n", ["links.tsv: unknown action VoiceInput.Speak"]),
    ("missing voice event", valid.replacing("VoiceSessionState.open", with: "-"),
      ["links.tsv: missing event VoiceSessionState.open"]),
    ("unknown panel event", valid.replacing("InputPanelState.open", with: "InputPanelState.gone"),
      ["links.tsv: unknown event InputPanelState.gone"]),
  ]

  var failures: [String] = []
  for (label, table, expected) in cases {
    let actual = try formalLinkProblems(table: table, models: models, sources: [swift])
    if actual != expected {
      failures.append("formal-links fixture \(label): expected \(expected), got \(actual)")
    }
  }
  let ungrouped = voice.replacing(
    #"Next == PanelStep \/ RecognizerStep"#, with: #"Next == PanelStep \/ Listen(1)"#)
  let expectedUngroupedError = #"VoiceInput.tla: expected Next to be PanelStep \/ RecognizerStep"#
  do {
    _ = try formalNextActions(ungrouped, model: "VoiceInput")
    failures.append(
      "formal-links fixture ungrouped step: expected '\(expectedUngroupedError)', succeeded")
  } catch {
    let actual = String(describing: error)
    if actual != expectedUngroupedError {
      failures.append(
        "formal-links fixture ungrouped step: expected '\(expectedUngroupedError)', got '\(actual)'"
      )
    }
  }
  return failures
}
