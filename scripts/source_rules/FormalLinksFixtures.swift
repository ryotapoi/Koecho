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
  let inputPanel = #"""
    Next == Open \/ Close
         \/ \E x \in {1, 2}, y \in BOOLEAN :
              Open(x, y)
         \* \/ Ignored
    Spec == Next
    """#
  let voice = #"""
    Next ==
      \/ \E x \in {1, 2} : Open(x)
    Spec == Next
    """#
  let models = try [
    "InputPanel": formalNextActions(inputPanel, model: "InputPanel"),
    "VoiceLocalFinalization": formalNextActions(voice, model: "VoiceLocalFinalization"),
  ]
  let header = "model\taction\tswift\tevents\n"
  let open = "InputPanel\tOpen\tInputPanelState.show\tInputPanelState.open\n"
  let close = "InputPanel\tClose\tInputPanelState\tInputPanelState.close\n"
  let audio = "VoiceLocalFinalization\tOpen\tVoiceSessionState.show\tVoiceSessionState.open\n"
  let valid = header + open + close + audio
  let cases: [(String, String, [String])] = [
    ("valid", valid, []),
    ("unknown type", header + open + close.replacing("InputPanelState\t", with: "NoType\t") + audio,
      ["links.tsv:3: unknown Swift declaration NoType"]),
    ("unknown function", valid.replacing("InputPanelState.show", with: "InputPanelState.absent"),
      ["links.tsv:2: unknown Swift declaration InputPanelState.absent"]),
    ("wrong owner", valid.replacing("InputPanelState.show", with: "InputPanelState.hidden"),
      ["links.tsv:2: unknown Swift declaration InputPanelState.hidden"]),
    ("missing action", header + open.replacing("InputPanelState.open", with: "InputPanelState.open InputPanelState.close") + audio,
      ["links.tsv: missing action InputPanel.Close"]),
    ("unknown action", valid + "VoiceLocalFinalization\tClose\t-\t-\n",
      ["links.tsv: unknown action VoiceLocalFinalization.Close"]),
    ("missing event", valid.replacing("InputPanelState.close", with: "-"),
      ["links.tsv: missing event InputPanelState.close"]),
    ("unknown event", valid.replacing("VoiceSessionState.open", with: "VoiceSessionState.open VoiceSessionState.close"),
      ["links.tsv: unknown event VoiceSessionState.close"]),
  ]

  var failures: [String] = []
  for (label, table, expected) in cases {
    let actual = try formalLinkProblems(table: table, models: models, sources: [swift])
    if actual != expected {
      failures.append("formal-links fixture \(label): expected \(expected), got \(actual)")
    }
  }
  return failures
}
