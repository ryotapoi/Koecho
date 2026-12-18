struct InputPanelToolbar {
  let panelActions: InputPanelState.AvailableActions
  let other: OtherActions

  var body: some View {
    let canChangeRecognition = !isRunningScript
    Button("Voice") {}.disabled(isRunningScript)
    Button("Voice") {}.disabled(canChangeRecognition)
    Button("Voice") {}.disabled(!canChangeRecognition)
    Button("Voice") {}.disabled(other.recognitionDisabled)
    Button("Voice") {}.disabled(panelActions.recognitionDisabled)
    Button("Script") {}.disabled(panelActions.scriptAction(for: script.id).executionDisabled)
    ForEach(others) { (panelActions: OtherActions) in
      Button("Voice") {}.disabled(panelActions.recognitionDisabled)
    }
    ForEach(others) { panelActions in
      Button("Voice") {}.disabled(panelActions.recognitionDisabled)
    }
    ForEach(others) { (_: OtherActions) in
      Button("Voice") {}.disabled(panelActions.recognitionDisabled)
    }
    ForEach(availableActions) { (panelActions: InputPanelState.AvailableActions) in
      Button("Voice") {}.disabled(panelActions.recognitionDisabled)
    }
    if let panelActions = override {
      Button("Voice") {}.disabled(panelActions.recognitionDisabled)
    } else {
      Button("Voice") {}.disabled(panelActions.recognitionDisabled)
    }
    Group { [panelActions = other] in
      Button("Voice") {}.disabled(panelActions.recognitionDisabled)
    }
    Group { [other] in
      Button("Voice") {}.disabled(panelActions.recognitionDisabled)
    }
    Group {
      guard let panelActions = override else { return }
      Button("Voice") {}.disabled(panelActions.recognitionDisabled)
    }
    for panelActions in others {
      Button("Voice") {}.disabled(panelActions.recognitionDisabled)
    }
    Group {
      let (panelActions, _) = pair
      Button("Voice") {}.disabled(panelActions.recognitionDisabled)
    }
    while let panelActions = next() {
      Button("Voice") {}.disabled(panelActions.recognitionDisabled)
    }
    switch override {
    case .some(let panelActions):
      Button("Voice") {}.disabled(panelActions.recognitionDisabled)
    case .none:
      Button("Voice") {}.disabled(panelActions.recognitionDisabled)
    }
    do {
      try work()
    } catch let panelActions {
      Button("Voice") {}.disabled(panelActions.recognitionDisabled)
    }
    Group {
      #if DEBUG
        let panelActions = other
      #endif
      Button("Voice") {}.disabled(panelActions.recognitionDisabled)
    }
  }
}
