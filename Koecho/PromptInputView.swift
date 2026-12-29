import AppKit
import KoechoCore
import KoechoPlatform
import SwiftUI

struct PromptInputView: View {
  @Binding var promptText: String
  @Binding var volatilePromptText: String
  let promptScript: Script
  let panelActions: InputPanelState.AvailableActions
  var onExecuteScript: () -> Void
  var onCancelPrompt: () -> Void
  var onPromptTextChanged: () -> Void = {}
  var isFocused: FocusState<Bool>.Binding

  private var displayedPromptText: Binding<String> {
    Binding(
      get: { promptText + volatilePromptText },
      set: { text in
        let changed = !text.utf16.elementsEqual((promptText + volatilePromptText).utf16)
        promptText = text
        volatilePromptText = ""
        if changed { onPromptTextChanged() }
      }
    )
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Label {
        Text(ScriptPresentation.identification(for: promptScript))
      } icon: {
        Image(systemName: "text.bubble.fill")
      }
      .font(.caption.weight(.bold))
      .foregroundStyle(Color(nsColor: .windowBackgroundColor))
      .padding(.horizontal, 10)
      .frame(minHeight: 30)
      .background(Color.primary.opacity(0.88), in: RoundedRectangle(cornerRadius: 8))

      TextField("Prompt", text: displayedPromptText)
        .focused(isFocused)
        .textFieldStyle(.plain)
        .font(.body)
        .onSubmit { onExecuteScript() }

      HStack(spacing: 8) {
        Spacer(minLength: 0)
        Button(action: onExecuteScript) {
          Label {
            Text("Run")
          } icon: {
            Image(systemName: "play.fill")
              .toolbarProgress(isShowing: panelActions.promptExecutionDisabled)
          }
        }
        .buttonStyle(.koechoToolbar(isPrimary: true))
        .disabled(panelActions.promptExecutionDisabled)

        Button {
          onCancelPrompt()
        } label: {
          Label("Cancel", systemImage: "xmark")
            .labelStyle(.iconOnly)
            .font(.body.weight(.medium))
            .frame(width: 44, height: 30)
            .foregroundStyle(panelActions.promptCancellationDisabled ? .secondary : .primary)
            .background(
              Color.primary.opacity(panelActions.promptCancellationDisabled ? 0.05 : 0.08),
              in: RoundedRectangle(cornerRadius: 8)
            )
            .overlay(
              RoundedRectangle(cornerRadius: 8)
                .strokeBorder(
                  Color.primary.opacity(panelActions.promptCancellationDisabled ? 0.08 : 0.12),
                  lineWidth: 1
                )
            )
        }
        .buttonStyle(.plain)
        .disabled(panelActions.promptCancellationDisabled)
      }
    }
    .padding(8)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
    .overlay {
      RoundedRectangle(cornerRadius: 10)
        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
    }
  }
}

#Preview("Empty") {
  struct Wrapper: View {
    @FocusState var isFocused: Bool
    var body: some View {
      PromptInputView(
        promptText: .constant(""),
        volatilePromptText: .constant(""),
        promptScript: Script(name: "AI Rewrite", scriptPath: "ai.sh"),
        panelActions: InputPanelState.closed.availableActions(),
        onExecuteScript: {},
        onCancelPrompt: {},
        isFocused: $isFocused
      )
    }
  }
  return Wrapper()
    .frame(width: 320)
}

#Preview("Run states") {
  struct Wrapper: View {
    @FocusState var isFocused: Bool
    let panelActions: InputPanelState.AvailableActions

    var body: some View {
      PromptInputView(
        promptText: .constant("箇条書きにして"),
        volatilePromptText: .constant(""),
        promptScript: Script(name: "AI Rewrite", scriptPath: "ai.sh"),
        panelActions: panelActions,
        onExecuteScript: {},
        onCancelPrompt: {},
        isFocused: $isFocused
      )
    }
  }
  let settings = KoechoCore.Settings(defaults: UserDefaults(suiteName: "preview-prompt-run-states")!)
  let script = Script(name: "AI Rewrite", scriptPath: "ai.sh")
  let id = UUID()
  @MainActor func panelActions(after action: InputPanelState.Action) -> InputPanelState.AvailableActions {
    let state = AppState(settings: settings)
    state.advanceInputPanel(.openWithHotkey(UUID()))
    state.advanceInputPanel(action)
    return state.panelActions
  }
  return VStack(spacing: 8) {
    Wrapper(panelActions: InputPanelState.closed.availableActions())
    Wrapper(panelActions: panelActions(
      after: .startManual(id: id, script: script, input: "", context: .init())))
    Wrapper(panelActions: panelActions(
      after: .confirm(id: id, target: .current, script: nil, speechTarget: .prompt)))
    Wrapper(panelActions: panelActions(
      after: .confirm(id: id, target: .current, script: script, speechTarget: .prompt)))
  }
  .frame(width: 320)
}
