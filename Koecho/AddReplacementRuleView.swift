import KoechoCore
import SwiftUI

struct AddReplacementRuleView: View {
  let pattern: String
  var isAddDisabled = false
  var isReplacementRulesProtected = false
  var onAdd: (ReplacementRule) -> Void
  var onCancel: () -> Void

  @State private var replacement = ""
  @State private var usesRegularExpression = false
  @State private var matchesWholeWord = false
  @FocusState private var isReplacementFocused: Bool

  private var patternValidationError: String? {
    ReplacementRule(pattern: pattern, usesRegularExpression: usesRegularExpression).validate()
  }

  private var isValid: Bool {
    patternValidationError == nil
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("Add Replacement Rule")
        .font(.headline)

      TextField(
        usesRegularExpression ? LocalizedStringResource("Pattern") : .textToReplace,
        text: .constant(pattern)
      )
        .disabled(true)

      TextField("Replacement", text: $replacement)
        .focused($isReplacementFocused)

      if let error = patternValidationError {
        Text(error)
          .font(.caption)
          .foregroundStyle(.red)
      }

      Toggle("Use Regular Expression", isOn: $usesRegularExpression)

      if !usesRegularExpression {
        Toggle("Match Whole Word", isOn: $matchesWholeWord)
      }

      if isReplacementRulesProtected {
        Text(
          "Saved replacement rules could not be read. Editing is disabled to protect the saved data."
        )
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      }

      HStack {
        Spacer()
        Button("Cancel") {
          onCancel()
        }
        .keyboardShortcut(.cancelAction)

        Button("Add") {
          let rule = ReplacementRule(
            pattern: pattern,
            replacement: replacement,
            usesRegularExpression: usesRegularExpression,
            matchesWholeWord: matchesWholeWord
          )
          onAdd(rule)
        }
        .keyboardShortcut(.defaultAction)
        .disabled(!isValid || isAddDisabled || isReplacementRulesProtected)
      }
    }
    .padding()
    .frame(width: 260)
    .onAppear {
      isReplacementFocused = true
    }
  }
}

// MARK: - Previews

#Preview("Default") {
  AddReplacementRuleView(
    pattern: "えーと",
    onAdd: { _ in },
    onCancel: {}
  )
}

#Preview("Empty") {
  AddReplacementRuleView(
    pattern: "",
    onAdd: { _ in },
    onCancel: {}
  )
}
