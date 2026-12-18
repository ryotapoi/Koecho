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
        ShortcutKeyRow(
          label: InputPanelShortcutConflict.Action.voiceInput.label,
          shortcutKey: $voiceInput.voiceInputShortcutKey
        )
        ShortcutKeyRow(
          label: InputPanelShortcutConflict.Action.nextLanguage.label,
          shortcutKey: $voiceInput.nextLanguageShortcutKey
        )
        ShortcutKeyRow(
          label: InputPanelShortcutConflict.Action.replaceSelection.label,
          shortcutKey: $replacement.replacementShortcutKey
        )
        ShortcutKeyRow(
          label: InputPanelShortcutConflict.Action.replaceAll.label,
          shortcutKey: $replacement.replacementAllShortcutKey
        )
        ShortcutKeyRow(
          label: InputPanelShortcutConflict.Action.nextReplacementCandidate.label,
          shortcutKey: $replacement.nextReplacementCandidateShortcutKey
        )
        ShortcutKeyRow(
          label: InputPanelShortcutConflict.Action.previousReplacementCandidate.label,
          shortcutKey: $replacement.previousReplacementCandidateShortcutKey
        )
        VStack(alignment: .leading, spacing: 4) {
          ShortcutKeyRow(
            label: InputPanelShortcutConflict.Action.autoRunCycle.label,
            shortcutKey: $script.autoRunShortcutKey
          )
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
}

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
