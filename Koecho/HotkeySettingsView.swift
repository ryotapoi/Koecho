import KoechoCore
import KoechoPlatform
import SwiftUI

struct HotkeySettingsView: View {
  @Bindable var settings: HotkeySettings
  @Bindable var voiceInput: VoiceInputSettings
  @Bindable var replacement: ReplacementSettings
  @Bindable var script: ScriptSettings
  let shortcutConflicts: [InputPanelShortcutConflict]

  private var keySelection: Binding<HotkeyKeyChoice> {
    Binding(
      get: {
        HotkeyKeyChoice(
          modifierKey: settings.hotkeyConfig.modifierKey, side: settings.hotkeyConfig.side)
      },
      set: { choice in
        settings.hotkeyConfig.modifierKey = choice.modifierKey
        settings.hotkeyConfig.side = choice.side
      }
    )
  }

  var body: some View {
    Form {
      Section("Hotkey") {
        Picker("Modifier Key", selection: keySelection) {
          ForEach(HotkeyKeyChoice.allChoices, id: \.self) { choice in
            Text(choice.displayName).tag(choice)
          }
        }
        Picker("Tap Mode", selection: $settings.hotkeyConfig.tapMode) {
          ForEach(TapMode.allCases, id: \.self) { mode in
            Text(mode.displayName).tag(mode)
          }
        }
        .pickerStyle(.radioGroup)
      }
      Section("Input panel shortcuts") {
        shortcutRow(.voiceInput, key: $voiceInput.voiceInputShortcutKey)
        shortcutRow(.nextLanguage, key: $voiceInput.nextLanguageShortcutKey)
        shortcutRow(.replaceSelection, key: $replacement.replacementShortcutKey)
        shortcutRow(.replaceAll, key: $replacement.replacementAllShortcutKey)
        shortcutRow(
          .nextReplacementCandidate, key: $replacement.nextReplacementCandidateShortcutKey)
        shortcutRow(
          .previousReplacementCandidate, key: $replacement.previousReplacementCandidateShortcutKey)
        VStack(alignment: .leading, spacing: 4) {
          shortcutRow(.autoRunCycle, key: $script.autoRunShortcutKey)
          Text("Cycle through scripts to auto-run on confirm")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      }
      InputPanelShortcutConflictSection(conflicts: shortcutConflicts)
    }
    .formStyle(.grouped)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
  }

  private func shortcutRow(
    _ action: InputPanelShortcutConflict.Action, key: Binding<ShortcutKey?>
  ) -> some View {
    let label = action.label
    return HStack {
      Text(label)
      Spacer()
      ShortcutKeyRecorder(label: label, shortcutKey: key)
        .frame(width: 120)
    }
  }
}

// MARK: - Previews

#Preview("Default") {
  let defaults = UserDefaults(suiteName: "preview-hotkey-default")!
  let settings = KoechoCore.Settings(defaults: defaults)
  HotkeySettingsView(
    settings: settings.hotkey,
    voiceInput: settings.voiceInput,
    replacement: settings.replacement,
    script: settings.script,
    shortcutConflicts: settings.inputPanelShortcutConflicts
  )
  .frame(width: 500, height: 500)
}
