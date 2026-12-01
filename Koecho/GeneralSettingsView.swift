import KoechoCore
import KoechoPlatform
import SwiftUI

struct GeneralSettingsView: View {
  let appState: AppState
  @Bindable var paste: PasteSettings
  @Bindable var volumeDucking: VolumeDuckingSettings
  let onSpeechLocalesChanged: @MainActor () async -> Void

  var body: some View {
    Form {
      VoiceInputSection(
        appState: appState,
        onSpeechLocalesChanged: onSpeechLocalesChanged
      )
      VolumeDuckingSection(volumeDucking: volumeDucking)
      Section("Clipboard") {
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
  return GeneralSettingsView(
    appState: AppState(settings: settings),
    paste: settings.paste,
    volumeDucking: settings.volumeDucking,
    onSpeechLocalesChanged: {}
  )
  .frame(width: 500, height: 600)
}
