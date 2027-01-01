import AudioToolbox
import CoreAudio

@MainActor
struct OutputVolumeDuckerCoreAudio {
  let defaultOutputDeviceID: @MainActor () -> AudioDeviceID?
  let deviceUID: @MainActor (AudioDeviceID) -> String?
  let deviceIDForUID: @MainActor (String) -> AudioDeviceID?
  let outputChannelCount: @MainActor (AudioDeviceID) -> UInt32
  let supportsOutputVolumeOnElement: @MainActor (AudioDeviceID, AudioObjectPropertyElement) -> Bool
  let readOutputVolume: @MainActor (AudioDeviceID, AudioObjectPropertyElement) -> Float?
  let setOutputVolume: @MainActor (Float, AudioDeviceID, AudioObjectPropertyElement) -> OSStatus
  let readOutputMute: @MainActor (AudioDeviceID) -> Bool?
  let setMute: @MainActor (Bool, AudioDeviceID) -> OSStatus
  let addPropertyListener: @MainActor (OutputVolumeDuckerListenerRegistration) -> Void
  let removePropertyListener: @MainActor (OutputVolumeDuckerListenerRegistration) -> Void
  let isBluetoothOutput: @MainActor (AudioDeviceID) -> Bool
  let isHeadsetWithMicrophone: @MainActor (AudioDeviceID, _ selectedMicrophoneUID: String?) -> Bool
  let isMicrophoneActiveInAnotherProcess: @MainActor () -> Bool
  let observeMicrophoneUsage: @MainActor (@escaping @MainActor () -> Void) -> @MainActor () -> Void
  let sleep: @MainActor (Duration) async throws -> Void

  func restoreOutputVolume(
    _ target: Float, deviceID: AudioDeviceID, element: AudioObjectPropertyElement
  ) -> Bool {
    guard let before = readOutputVolume(deviceID, element) else { return false }
    if abs(before - target) < 0.001 { return true }
    guard setOutputVolume(target, deviceID, element) == noErr,
      let after = readOutputVolume(deviceID, element)
    else { return false }
    return after != before && abs(after - target) <= 1.0 / 32
  }

  func isMuted(_ deviceID: AudioDeviceID) -> Bool {
    readOutputMute(deviceID) == true
  }

  func supportsMainOutputVolume(_ deviceID: AudioDeviceID) -> Bool {
    supportsOutputVolumeOnElement(deviceID, kAudioObjectPropertyElementMain)
  }

  func outputVolumes(of deviceID: AudioDeviceID) -> [AudioObjectPropertyElement: Float] {
    var volumes: [AudioObjectPropertyElement: Float] = [:]
    for element in outputVolumeElements(of: deviceID) {
      volumes[element] = readOutputVolume(deviceID, element)
    }
    return volumes
  }

  private func outputVolumeElements(of deviceID: AudioDeviceID) -> [AudioObjectPropertyElement] {
    if supportsMainOutputVolume(deviceID) {
      return [kAudioObjectPropertyElementMain]
    }
    let channelCount = outputChannelCount(deviceID)
    guard channelCount > 0 else { return [] }
    return (1...channelCount).filter { supportsOutputVolumeOnElement(deviceID, $0) }
  }
}

extension OutputVolumeDuckerCoreAudio {
  static let live = OutputVolumeDuckerCoreAudio(
    defaultOutputDeviceID: readDefaultOutputDeviceID,
    deviceUID: AudioDeviceListing.deviceUID(for:),
    deviceIDForUID: AudioDeviceListing.resolveDeviceID(forUID:),
    outputChannelCount: readOutputChannelCount,
    supportsOutputVolumeOnElement: { deviceID, element in
      var address = outputAddress(kAudioDevicePropertyVolumeScalar, element: element)
      guard AudioObjectHasProperty(deviceID, &address) else { return false }
      var settable: DarwinBoolean = false
      return AudioObjectIsPropertySettable(deviceID, &address, &settable) == noErr
        && settable.boolValue
    },
    readOutputVolume: { deviceID, element in
      var address = outputAddress(kAudioDevicePropertyVolumeScalar, element: element)
      var volume: Float32 = 0
      var size = UInt32(MemoryLayout<Float32>.size)
      guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &volume) == noErr
      else { return nil }
      return volume
    },
    setOutputVolume: { volume, deviceID, element in
      var address = outputAddress(kAudioDevicePropertyVolumeScalar, element: element)
      var value = volume
      return AudioObjectSetPropertyData(
        deviceID, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &value)
    },
    readOutputMute: { deviceID in
      var address = outputAddress(kAudioDevicePropertyMute)
      var value: UInt32 = 0
      var size = UInt32(MemoryLayout<UInt32>.size)
      guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value) == noErr
      else { return nil }
      return value != 0
    },
    setMute: { mute, deviceID in
      var address = outputAddress(kAudioDevicePropertyMute)
      var value: UInt32 = mute ? 1 : 0
      return AudioObjectSetPropertyData(
        deviceID, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
    },
    addPropertyListener: { listener in
      var address = listener.address
      AudioObjectAddPropertyListenerBlock(
        listener.objectID, &address, listener.queue, listener.block)
    },
    removePropertyListener: { listener in
      var address = listener.address
      AudioObjectRemovePropertyListenerBlock(
        listener.objectID, &address, listener.queue, listener.block)
    },
    isBluetoothOutput: AudioDeviceListing.isBluetooth,
    isHeadsetWithMicrophone: { deviceID, selectedMicrophoneUID in
      let microphone =
        selectedMicrophoneUID.flatMap(AudioDeviceListing.resolveDeviceID(forUID:))
        ?? AudioDeviceListing.defaultInputDeviceID()
      guard let microphone else { return false }
      return AudioDeviceListing.isSameBluetoothHeadset(deviceID, microphone)
    },
    isMicrophoneActiveInAnotherProcess: MicrophoneUsage.isActiveInAnotherProcess,
    observeMicrophoneUsage: { onChange in
      let observation = MicrophoneUsageObservation(onChange: onChange)
      return { observation.cancel() }
    },
    sleep: { try await Task.sleep(for: $0) }
  )

  static func outputAddress(
    _ selector: AudioObjectPropertySelector,
    element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
  ) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(
      mSelector: selector, mScope: kAudioObjectPropertyScopeOutput, mElement: element)
  }

  private static func readDefaultOutputDeviceID() -> AudioDeviceID? {
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyDefaultOutputDevice,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
    var deviceID: AudioDeviceID = kAudioObjectUnknown
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    guard
      AudioObjectGetPropertyData(
        AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID
      ) == noErr, deviceID != kAudioObjectUnknown
    else { return nil }
    return deviceID
  }

  private static func readOutputChannelCount(of deviceID: AudioDeviceID) -> UInt32 {
    var address = outputAddress(kAudioDevicePropertyStreamConfiguration)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr,
      size > 0
    else { return 0 }

    let buffer = UnsafeMutableRawPointer.allocate(
      byteCount: Int(size),
      alignment: MemoryLayout<AudioBufferList>.alignment
    )
    defer { buffer.deallocate() }
    let bufferList = buffer.assumingMemoryBound(to: AudioBufferList.self)
    guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, bufferList) == noErr
    else { return 0 }
    return UnsafeMutableAudioBufferListPointer(bufferList).reduce(0) { $0 + $1.mNumberChannels }
  }
}
