import AudioToolbox
import CoreAudio
import IOKit.audio

public struct AudioInputDevice: Identifiable, Equatable, Sendable {
  public let audioDeviceID: AudioDeviceID
  public let uid: String
  public let name: String
  public var id: String { uid }

  public init(audioDeviceID: AudioDeviceID, uid: String, name: String) {
    self.audioDeviceID = audioDeviceID
    self.uid = uid
    self.name = name
  }
}

public enum AudioDeviceListing {
  public static func resolveDeviceID(forUID uid: String) -> AudioDeviceID? {
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyDeviceForUID,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
    var cfUID: CFString = uid as CFString
    var deviceID: AudioDeviceID = kAudioObjectUnknown
    var size = UInt32(MemoryLayout<AudioValueTranslation>.size)

    let status = withUnsafeMutablePointer(to: &cfUID) { uidPtr in
      withUnsafeMutablePointer(to: &deviceID) { devicePtr in
        var translation = AudioValueTranslation(
          mInputData: uidPtr,
          mInputDataSize: UInt32(MemoryLayout<CFString>.size),
          mOutputData: devicePtr,
          mOutputDataSize: UInt32(MemoryLayout<AudioDeviceID>.size)
        )
        return AudioObjectGetPropertyData(
          AudioObjectID(kAudioObjectSystemObject), &address, 0, nil,
          &size, &translation
        )
      }
    }
    guard status == noErr, deviceID != kAudioObjectUnknown else { return nil }
    return deviceID
  }

  public static func defaultInputDeviceID() -> AudioDeviceID? {
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyDefaultInputDevice,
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

  static func isHeadphones(_ deviceID: AudioDeviceID) -> Bool {
    outputStreams(of: deviceID).contains { stream in
      guard let terminalType = terminalType(of: stream) else { return false }
      return terminalType == kAudioStreamTerminalTypeHeadphones
        || terminalType == UInt32(OUTPUT_HEADPHONES)
        || terminalType == UInt32(BIDIRECTIONAL_HEADSET)
    }
  }

  private static func outputStreams(of deviceID: AudioDeviceID) -> [AudioStreamID] {
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioDevicePropertyStreams,
      mScope: kAudioObjectPropertyScopeOutput,
      mElement: kAudioObjectPropertyElementMain
    )
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr, size > 0
    else { return [] }
    let stride = MemoryLayout<AudioStreamID>.size
    var streams = [AudioStreamID](repeating: kAudioObjectUnknown, count: Int(size) / stride)
    guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &streams) == noErr
    else { return [] }
    return Array(streams.prefix(Int(size) / stride))
  }

  private static func terminalType(of stream: AudioStreamID) -> UInt32? {
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioStreamPropertyTerminalType,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
    var terminalType: UInt32 = 0
    var size = UInt32(MemoryLayout<UInt32>.size)
    guard AudioObjectGetPropertyData(stream, &address, 0, nil, &size, &terminalType) == noErr
    else { return nil }
    return terminalType
  }

  static func isSameBluetoothHeadset(_ first: AudioDeviceID, _ second: AudioDeviceID) -> Bool {
    guard isBluetooth(first), isBluetooth(second),
      let firstUID = deviceUID(for: first), let secondUID = deviceUID(for: second)
    else { return false }
    return bluetoothAddress(inUID: firstUID) == bluetoothAddress(inUID: secondUID)
  }

  static func bluetoothAddress(inUID uid: String) -> Substring {
    uid[..<(uid.lastIndex(of: ":") ?? uid.endIndex)]
  }

  static func nominalSampleRate(of deviceID: AudioDeviceID) -> Double? {
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioDevicePropertyNominalSampleRate,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
    var sampleRate = 0.0
    var size = UInt32(MemoryLayout<Double>.size)
    guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &sampleRate) == noErr,
      sampleRate > 0
    else { return nil }
    return sampleRate
  }

  static func isBluetooth(_ deviceID: AudioDeviceID) -> Bool {
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioDevicePropertyTransportType,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
    var transport: UInt32 = 0
    var size = UInt32(MemoryLayout<UInt32>.size)
    guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &transport) == noErr
    else { return false }
    return transport == kAudioDeviceTransportTypeBluetooth
      || transport == kAudioDeviceTransportTypeBluetoothLE
  }

  static func enumerateInputDevices() -> [AudioInputDevice] {
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyDevices,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
    var size: UInt32 = 0
    guard
      AudioObjectGetPropertyDataSize(
        AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size
      ) == noErr, size > 0
    else { return [] }

    let count = Int(size) / MemoryLayout<AudioDeviceID>.size
    var deviceIDs = [AudioDeviceID](repeating: kAudioObjectUnknown, count: count)
    guard
      AudioObjectGetPropertyData(
        AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceIDs
      ) == noErr
    else { return [] }

    return deviceIDs.compactMap { deviceID -> AudioInputDevice? in
      guard !isAggregateDevice(deviceID) else { return nil }
      guard hasInputChannels(deviceID) else { return nil }
      guard let uid = deviceUID(for: deviceID) else { return nil }
      let name = deviceName(for: deviceID) ?? uid
      return AudioInputDevice(audioDeviceID: deviceID, uid: uid, name: name)
    }
  }

  static func supportsVolumeControl(_ deviceID: AudioDeviceID) -> Bool {
    supportsVolumeOnElement(deviceID, element: kAudioObjectPropertyElementMain)
      || supportsVolumeOnElement(deviceID, element: 1)
  }

  static func supportsVolumeOnElement(
    _ deviceID: AudioDeviceID, element: AudioObjectPropertyElement
  ) -> Bool {
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioDevicePropertyVolumeScalar,
      mScope: kAudioObjectPropertyScopeInput,
      mElement: element
    )
    guard AudioObjectHasProperty(deviceID, &address) else { return false }
    var settable: DarwinBoolean = false
    guard AudioObjectIsPropertySettable(deviceID, &address, &settable) == noErr else {
      return false
    }
    return settable.boolValue
  }

  private static func isAggregateDevice(_ deviceID: AudioDeviceID) -> Bool {
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioObjectPropertyClass,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
    var classID: AudioClassID = 0
    var size = UInt32(MemoryLayout<AudioClassID>.size)
    guard
      AudioObjectGetPropertyData(
        deviceID, &address, 0, nil, &size, &classID
      ) == noErr
    else { return false }
    return classID == kAudioAggregateDeviceClassID
  }

  private static func hasInputChannels(_ deviceID: AudioDeviceID) -> Bool {
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioDevicePropertyStreamConfiguration,
      mScope: kAudioObjectPropertyScopeInput,
      mElement: kAudioObjectPropertyElementMain
    )
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr,
      size > 0
    else { return false }

    let rawPointer = UnsafeMutableRawPointer.allocate(
      byteCount: Int(size),
      alignment: MemoryLayout<AudioBufferList>.alignment
    )
    defer { rawPointer.deallocate() }
    let ablPointer = rawPointer.assumingMemoryBound(to: AudioBufferList.self)

    guard
      AudioObjectGetPropertyData(
        deviceID, &address, 0, nil, &size, ablPointer
      ) == noErr
    else { return false }

    let abl = UnsafeMutableAudioBufferListPointer(ablPointer)
    return abl.contains { $0.mNumberChannels > 0 }
  }

  private static func deviceUID(for deviceID: AudioDeviceID) -> String? {
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioDevicePropertyDeviceUID,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
    return getStringProperty(deviceID: deviceID, address: &address)
  }

  private static func deviceName(for deviceID: AudioDeviceID) -> String? {
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioObjectPropertyName,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
    return getStringProperty(deviceID: deviceID, address: &address)
  }

  private static func getStringProperty(
    deviceID: AudioDeviceID,
    address: inout AudioObjectPropertyAddress
  ) -> String? {
    var value: Unmanaged<CFString>?
    var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    guard
      AudioObjectGetPropertyData(
        deviceID, &address, 0, nil, &size, &value
      ) == noErr, let cfString = value
    else { return nil }
    return cfString.takeRetainedValue() as String
  }
}
