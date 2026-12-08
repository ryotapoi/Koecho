import KoechoCore
import KoechoPlatform
import SwiftUI

struct HotkeySettingsView: View {
  @Bindable var settings: HotkeySettings
  @Bindable var voiceInput: VoiceInputSettings
  @Bindable var replacement: ReplacementSettings
  @Bindable var script: ScriptSettings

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
        HStack {
          let label: LocalizedStringResource = "Voice input shortcut"
          Text(label)
          Spacer()
          ShortcutKeyRecorder(label: label, shortcutKey: $voiceInput.voiceInputShortcutKey)
            .frame(width: 120)
        }
        HStack {
          let label: LocalizedStringResource = "Switch to next language"
          Text(label)
          Spacer()
          ShortcutKeyRecorder(label: label, shortcutKey: $voiceInput.nextLanguageShortcutKey)
            .frame(width: 120)
        }
        HStack {
          let label: LocalizedStringResource = "Replacement shortcut"
          Text(label)
          Spacer()
          ShortcutKeyRecorder(label: label, shortcutKey: $replacement.replacementShortcutKey)
            .frame(width: 120)
        }
        HStack {
          let label: LocalizedStringResource = .replaceAllShortcut
          Text(label)
          Spacer()
          ShortcutKeyRecorder(label: label, shortcutKey: $replacement.replacementAllShortcutKey)
            .frame(width: 120)
        }
        HStack {
          let label: LocalizedStringResource = .nextReplacementCandidate
          Text(label)
          Spacer()
          ShortcutKeyRecorder(label: label, shortcutKey: $replacement.nextReplacementCandidateShortcutKey)
            .frame(width: 120)
        }
        HStack {
          let label: LocalizedStringResource = .previousReplacementCandidate
          Text(label)
          Spacer()
          ShortcutKeyRecorder(label: label, shortcutKey: $replacement.previousReplacementCandidateShortcutKey)
            .frame(width: 120)
        }
        VStack(alignment: .leading, spacing: 4) {
          HStack {
            let label: LocalizedStringResource = "Auto-run cycle shortcut"
            Text(label)
            Spacer()
            ShortcutKeyRecorder(label: label, shortcutKey: $script.autoRunShortcutKey)
              .frame(width: 120)
          }
          Text("Cycle through scripts to auto-run on confirm")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      }
    }
    .formStyle(.grouped)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
  }
}

// MARK: - Previews

#Preview("Default") {
  let defaults = UserDefaults(suiteName: "preview-hotkey-default")!
  HotkeySettingsView(
    settings: HotkeySettings(defaults: defaults),
    voiceInput: VoiceInputSettings(defaults: defaults),
    replacement: ReplacementSettings(defaults: defaults),
    script: ScriptSettings(defaults: defaults)
  )
  .frame(width: 500, height: 500)
}
