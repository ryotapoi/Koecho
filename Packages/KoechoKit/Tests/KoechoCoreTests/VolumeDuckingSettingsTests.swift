import Foundation
import KoechoTestSupport
import Testing

@testable import KoechoCore

@MainActor
struct VolumeDuckingSettingsTests {
  private func makeDefaults() -> UserDefaults {
    TemporaryDefaultsSuite().open()
  }

  @Test func defaultVolumeDuckingSettings() {
    let settings = VolumeDuckingSettings(defaults: makeDefaults())
    #expect(settings.isVolumeDuckingEnabled == false)
    #expect(settings.volumeDuckingLevel == 0.05)
    #expect(settings.headphoneDucking == .keep)
    #expect(settings.keepsVolumeWhileMicrophoneInUse)
  }

  @Test(arguments: HeadphoneDucking.allCases)
  func persistsVolumeDuckingSettings(headphoneDucking: HeadphoneDucking) {
    let defaults = makeDefaults()

    let settings = VolumeDuckingSettings(defaults: defaults)
    settings.isVolumeDuckingEnabled = true
    settings.volumeDuckingLevel = 0.5
    settings.headphoneDucking = headphoneDucking
    settings.keepsVolumeWhileMicrophoneInUse = false

    let reloaded = VolumeDuckingSettings(defaults: defaults)
    #expect(reloaded.isVolumeDuckingEnabled == true)
    #expect(reloaded.volumeDuckingLevel == 0.5)
    #expect(reloaded.headphoneDucking == headphoneDucking)
    #expect(!reloaded.keepsVolumeWhileMicrophoneInUse)
  }

  @Test func clampsVolumeDuckingLevel() {
    let settings = VolumeDuckingSettings(defaults: makeDefaults())

    settings.volumeDuckingLevel = -0.5
    #expect(settings.volumeDuckingLevel == 0.0)

    settings.volumeDuckingLevel = 1.5
    #expect(settings.volumeDuckingLevel == 1.0)

    settings.volumeDuckingLevel = 0.7
    #expect(settings.volumeDuckingLevel == 0.7)
  }

  @Test func clampsVolumeDuckingLevelOnInit() {
    let defaults = makeDefaults()
    defaults.set(Float(-0.5), forKey: "volumeDuckingLevel")

    let settings = VolumeDuckingSettings(defaults: defaults)
    #expect(settings.volumeDuckingLevel == 0.0)
  }
}
