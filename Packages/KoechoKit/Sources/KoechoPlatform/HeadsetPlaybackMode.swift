import CoreAudio
import KoechoCore
import os

@MainActor
enum HeadsetPlaybackMode {
  static func requestReturn(afterRecordingFrom microphone: AudioDeviceID) {
    guard let output = OutputVolumeDuckerCoreAudio.live.defaultOutputDeviceID(),
      AudioDeviceListing.isSameBluetoothHeadset(output, microphone),
      let playbackRate = availableSampleRates(of: output).max(),
      AudioDeviceListing.nominalSampleRate(of: output) != playbackRate
    else { return }
    var address = globalAddress(kAudioDevicePropertyNominalSampleRate)
    var rate = playbackRate
    let status = AudioObjectSetPropertyData(
      output, &address, 0, nil, UInt32(MemoryLayout<Double>.size), &rate)
    if status != noErr {
      Logger(subsystem: Logger.koechoSubsystem, category: "HeadsetPlaybackMode").warning(
        "Failed to request playback sample rate for device \(output) (status \(status))")
    }
  }

  private static func availableSampleRates(of deviceID: AudioDeviceID) -> [Double] {
    var address = globalAddress(kAudioDevicePropertyAvailableNominalSampleRates)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr else {
      return []
    }
    var ranges = [AudioValueRange](
      repeating: AudioValueRange(), count: Int(size) / MemoryLayout<AudioValueRange>.stride)
    guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &ranges) == noErr else {
      return []
    }
    return ranges.map(\.mMaximum)
  }

  private static func globalAddress(
    _ selector: AudioObjectPropertySelector
  ) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(
      mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain)
  }
}
