import KoechoCore
import KoechoPlatform
import SwiftUI

struct GeneralSettingsView: View {
  let appState: AppState
  @Bindable var paste: PasteSettings
  @Bindable var volumeDucking: VolumeDuckingSettings
  let onChangeRecognition: @MainActor (InputPanelState.RecognitionChange) async -> Void
  let onSpeechLocalesChanged: @MainActor () async -> Void

  var body: some View {
    Form {
      VoiceInputSection(
        appState: appState,
        onChangeRecognition: onChangeRecognition,
        onSpeechLocalesChanged: onSpeechLocalesChanged
      )
      VolumeDuckingSection(volumeDucking: volumeDucking)
      Section("Clipboard") {
        Toggle(isOn: $paste.pinsApplicationAtInputStart) {
          VStack(alignment: .leading, spacing: 3) {
            Text("Paste into the app active when input starts")
            Text("When off, text is pasted into the frontmost app when you confirm.")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }
        TextField("Clipboard restore delay (sec)", value: $paste.pasteDelay, format: .number)
      }
    }
    .formStyle(.grouped)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
  }
}

// MARK: - Previews

#Preview("Default") {
  let defaults = UserDefaults(suiteName: "preview-general-default")!
  let settings = KoechoCore.Settings(defaults: defaults)
  settings.voiceInput.isVoiceInputEnabled = true
  let appState = AppState(settings: settings)
  return GeneralSettingsView(
    appState: appState,
    paste: settings.paste,
    volumeDucking: settings.volumeDucking,
    onChangeRecognition: { appState.changeRecognition($0) },
    onSpeechLocalesChanged: {}
  )
  .frame(width: 500, height: 600)
}
