import KoechoCore
import SwiftUI

struct VolumeDuckingSection: View {
  @Bindable var volumeDucking: VolumeDuckingSettings

  var body: some View {
    Section("Volume Ducking") {
      Toggle(
        "Lower system volume while input panel is open", isOn: $volumeDucking.isVolumeDuckingEnabled
      )
      if volumeDucking.isVolumeDuckingEnabled {
        AudioVolumeSettingsRow(label: Text("Target volume")) {
          HStack {
            Slider(
              value: $volumeDucking.volumeDuckingLevel,
              in: 0...1
            ) {
              Text("Target volume")
            }
            .labelsHidden()
            Text("\(Int(round(volumeDucking.volumeDuckingLevel * 100)))%")
              .monospacedDigit()
              .frame(width: 40, alignment: .trailing)
          }
        }
        Text(
          "System output volume will be lowered to this level (or kept as-is if already lower) while the input panel is visible."
        )
        .font(.caption)
        .foregroundStyle(.secondary)
        Picker(
          "When a Bluetooth headset is both microphone and output",
          selection: $volumeDucking.headsetDucking
        ) {
          Text("Don't lower").tag(HeadsetDucking.keep)
          Text("Mute").tag(HeadsetDucking.mute)
          Text("Lower").tag(HeadsetDucking.lower)
        }
        Toggle(
          "Don't lower while another app uses a microphone",
          isOn: $volumeDucking.keepsVolumeWhileMicrophoneInUse)
      }
    }
  }
}

#Preview("Enabled") {
  let defaults = UserDefaults(suiteName: "preview-ducking-enabled")!
  let settings = VolumeDuckingSettings(defaults: defaults)
  settings.isVolumeDuckingEnabled = true
  settings.headsetDucking = .mute
  return Form {
    VolumeDuckingSection(volumeDucking: settings)
  }
  .formStyle(.grouped)
  .frame(width: 450, height: 340)
}

#Preview("Disabled") {
  let defaults = UserDefaults(suiteName: "preview-ducking-disabled")!
  let settings = VolumeDuckingSettings(defaults: defaults)
  return Form {
    VolumeDuckingSection(volumeDucking: settings)
  }
  .formStyle(.grouped)
  .frame(width: 450, height: 150)
}
