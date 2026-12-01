import KoechoCore
import SwiftUI

struct PromptInputView: View {
  @Binding var promptText: String
  @Binding var volatilePromptText: String
  let promptScript: Script
  let isRunningScript: Bool
  var isProcessingConfirmation: () -> Bool = { false }
  var onExecuteScript: (Script) async -> Void
  var onCancelPrompt: () -> Void
  var isFocused: FocusState<Bool>.Binding

  private var displayedPromptText: Binding<String> {
    Binding(
      get: { promptText + volatilePromptText },
      set: {
        promptText = $0
        volatilePromptText = ""
      }
    )
  }

  var body: some View {
    let isBusy = isRunningScript || isProcessingConfirmation()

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
        .onSubmit {
          executePrompt()
        }

      HStack(spacing: 8) {
        Spacer(minLength: 0)
        Button(action: executePrompt) {
          Label {
            Text("Run")
          } icon: {
            Image(systemName: "play.fill")
              .toolbarProgress(isShowing: isBusy)
          }
        }
        .buttonStyle(.koechoToolbar(isPrimary: true))
        .disabled(isBusy)

        Button {
          onCancelPrompt()
        } label: {
          Label("Cancel", systemImage: "xmark")
            .labelStyle(.iconOnly)
            .font(.body.weight(.medium))
            .frame(width: 44, height: 30)
            .foregroundStyle(isRunningScript ? .secondary : .primary)
            .background(
              Color.primary.opacity(isRunningScript ? 0.05 : 0.08),
              in: RoundedRectangle(cornerRadius: 8)
            )
            .overlay(
              RoundedRectangle(cornerRadius: 8)
                .strokeBorder(Color.primary.opacity(isRunningScript ? 0.08 : 0.12), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .disabled(isRunningScript)
      }
    }
    .padding(8)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
    .overlay {
      RoundedRectangle(cornerRadius: 10)
        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
    }
  }

  private func executePrompt() {
    guard !isProcessingConfirmation() else { return }
    Task { await onExecuteScript(promptScript) }
  }
}

// MARK: - Previews

#Preview("Empty") {
  struct Wrapper: View {
    @FocusState var isFocused: Bool
    var body: some View {
      PromptInputView(
        promptText: .constant(""),
        volatilePromptText: .constant(""),
        promptScript: Script(name: "AI Rewrite", scriptPath: "ai.sh"),
        isRunningScript: false,
        onExecuteScript: { _ in },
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
    let isRunningScript: Bool
    let isConfirming: Bool

    var body: some View {
      PromptInputView(
        promptText: .constant("箇条書きにして"),
        volatilePromptText: .constant(""),
        promptScript: Script(name: "AI Rewrite", scriptPath: "ai.sh"),
        isRunningScript: isRunningScript,
        isProcessingConfirmation: { isConfirming },
        onExecuteScript: { _ in },
        onCancelPrompt: {},
        isFocused: $isFocused
      )
    }
  }
  return VStack(spacing: 8) {
    Wrapper(isRunningScript: false, isConfirming: false)
    Wrapper(isRunningScript: true, isConfirming: false)
    Wrapper(isRunningScript: false, isConfirming: true)
    Wrapper(isRunningScript: true, isConfirming: true)
  }
  .frame(width: 320)
}
