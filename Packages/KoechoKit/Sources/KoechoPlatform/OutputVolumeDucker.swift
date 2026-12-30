import AudioToolbox
import CoreAudio
import KoechoCore
import Observation
import os

@MainActor
public protocol VolumeDucking {
  func duck()
  func restore()
  func captureDidStart()
  func captureWillStop()
}

@MainActor
final class OutputVolumeDuckerListenerRegistration {
  let objectID: AudioObjectID
  let address: AudioObjectPropertyAddress
  let queue: DispatchQueue
  let block: AudioObjectPropertyListenerBlock

  init(
    objectID: AudioObjectID,
    address: AudioObjectPropertyAddress,
    queue: DispatchQueue,
    block: @escaping AudioObjectPropertyListenerBlock
  ) {
    self.objectID = objectID
    self.address = address
    self.queue = queue
    self.block = block
  }
}

@MainActor
struct OutputVolumeDuckerCoreAudio {
  let defaultOutputDeviceID: @MainActor () -> AudioDeviceID?
  let outputChannelCount: @MainActor (AudioDeviceID) -> UInt32
  let supportsOutputVolumeOnElement: @MainActor (AudioDeviceID, AudioObjectPropertyElement) -> Bool
  let readOutputVolume: @MainActor (AudioDeviceID, AudioObjectPropertyElement) -> Float?
  let setOutputVolume: @MainActor (Float, AudioDeviceID, AudioObjectPropertyElement) -> OSStatus
  let addPropertyListener: @MainActor (OutputVolumeDuckerListenerRegistration) -> Void
  let removePropertyListener: @MainActor (OutputVolumeDuckerListenerRegistration) -> Void
  let isHeadphones: @MainActor (AudioDeviceID) -> Bool
  let usesBluetoothMicrophone: @MainActor (_ selectedMicrophoneUID: String?) -> Bool
  let isMicrophoneActiveInAnotherProcess: @MainActor () -> Bool
}

@MainActor @Observable
public final class OutputVolumeDucker: VolumeDucking {
  private struct SavedOutputVolume {
    let deviceID: AudioDeviceID
    let element: AudioObjectPropertyElement
    let volume: Float
  }

  private let logger = Logger(subsystem: Logger.koechoSubsystem, category: "OutputVolumeDucker")
  private let settings: VolumeDuckingSettings
  private let voiceInput: VoiceInputSettings
  @ObservationIgnored private let coreAudio: OutputVolumeDuckerCoreAudio?

  public private(set) var isDucked = false

  @ObservationIgnored private var lowersOnlyDuringCapture = false
  @ObservationIgnored private var isCapturing = false
  @ObservationIgnored private var outputsToHeadphones = false
  @ObservationIgnored private var savedVolumes: [SavedOutputVolume] = []
  @ObservationIgnored private var defaultOutputDeviceListener:
    OutputVolumeDuckerListenerRegistration?

  public init(settings: VolumeDuckingSettings, voiceInput: VoiceInputSettings) {
    self.settings = settings
    self.voiceInput = voiceInput
    self.coreAudio = nil
  }

  init(
    settings: VolumeDuckingSettings, voiceInput: VoiceInputSettings,
    coreAudio: OutputVolumeDuckerCoreAudio
  ) {
    self.settings = settings
    self.voiceInput = voiceInput
    self.coreAudio = coreAudio
  }

  isolated deinit {
    restore()
  }

  public func duck() {
    guard settings.isVolumeDuckingEnabled, !isDucked else { return }

    installOutputDeviceListener()
    isDucked = true
    lowersOnlyDuringCapture = usesBluetoothMicrophone()
    handleOutputDeviceChanged()
  }

  public func restore() {
    guard isDucked else { return }

    restoreSavedVolumes()
    removeOutputDeviceListener()
    isDucked = false
    isCapturing = false
  }

  public func captureDidStart() {
    isCapturing = true
    guard isDucked, lowersOnlyDuringCapture, savedVolumes.isEmpty else { return }
    lowerOutputVolume()
  }

  public func captureWillStop() {
    isCapturing = false
    guard lowersOnlyDuringCapture else { return }
    restoreSavedVolumes()
  }

  func handleOutputDeviceChanged() {
    guard isDucked else { return }

    restoreSavedVolumes()
    outputsToHeadphones = defaultOutputDeviceID().map(isHeadphones) ?? false
    guard isCapturing || !lowersOnlyDuringCapture else { return }
    lowerOutputVolume()
  }

  private func lowerOutputVolume() {
    if settings.keepsHeadphoneVolume, outputsToHeadphones { return }
    if settings.keepsVolumeWhileMicrophoneInUse, isMicrophoneActiveInAnotherProcess() {
      logger.info("Kept output volume because another process is using a microphone")
      return
    }

    guard let deviceID = defaultOutputDeviceID() else {
      logger.info("No default output device")
      return
    }

    let elements = outputVolumeElements(for: deviceID)
    guard !elements.isEmpty else {
      logger.info("Output device does not support volume control")
      return
    }

    let duckingLevel = settings.volumeDuckingLevel
    for element in elements {
      guard let currentVolume = readOutputVolume(deviceID: deviceID, element: element) else {
        logger.warning("Failed to read output volume for device \(deviceID), element \(element)")
        continue
      }
      guard currentVolume > duckingLevel else { continue }

      let status = setOutputVolume(duckingLevel, deviceID: deviceID, element: element)
      guard status == noErr else {
        logger.warning(
          "Failed to duck output volume for device \(deviceID), element \(element) (status \(status))"
        )
        continue
      }
      savedVolumes.append(
        SavedOutputVolume(deviceID: deviceID, element: element, volume: currentVolume))
      logger.info(
        "Requested output volume reduction for device \(deviceID), element \(element) from \(currentVolume) to \(duckingLevel)"
      )
    }
  }

  private func restoreSavedVolumes() {
    for saved in savedVolumes {
      let status = setOutputVolume(saved.volume, deviceID: saved.deviceID, element: saved.element)
      guard status == noErr else {
        logger.warning(
          "Failed to restore output volume for device \(saved.deviceID), element \(saved.element) (status \(status))"
        )
        continue
      }
      logger.info(
        "Requested output volume restore for device \(saved.deviceID), element \(saved.element) to \(saved.volume)"
      )
    }
    savedVolumes.removeAll()
  }

  private func isHeadphones(_ deviceID: AudioDeviceID) -> Bool {
    if let coreAudio {
      return coreAudio.isHeadphones(deviceID)
    }
    return AudioDeviceListing.isHeadphones(deviceID)
  }

  private func usesBluetoothMicrophone() -> Bool {
    let uid = voiceInput.audioInputDeviceUID
    if let coreAudio {
      return coreAudio.usesBluetoothMicrophone(uid)
    }
    let microphone =
      uid.flatMap(AudioDeviceListing.resolveDeviceID(forUID:))
      ?? AudioDeviceListing.defaultInputDeviceID()
    return microphone.map(AudioDeviceListing.isBluetooth) ?? false
  }

  private func isMicrophoneActiveInAnotherProcess() -> Bool {
    if let coreAudio {
      return coreAudio.isMicrophoneActiveInAnotherProcess()
    }
    return MicrophoneUsage.isActiveInAnotherProcess()
  }

  private func defaultOutputDeviceID() -> AudioDeviceID? {
    if let coreAudio {
      return coreAudio.defaultOutputDeviceID()
    }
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

  private func outputVolumeElements(for deviceID: AudioDeviceID) -> [AudioObjectPropertyElement] {
    if supportsOutputVolumeOnElement(deviceID, element: kAudioObjectPropertyElementMain) {
      return [kAudioObjectPropertyElementMain]
    }
    let channelCount = outputChannelCount(for: deviceID)
    guard channelCount > 0 else { return [] }
    return (1...channelCount).filter { supportsOutputVolumeOnElement(deviceID, element: $0) }
  }

  private func outputChannelCount(for deviceID: AudioDeviceID) -> UInt32 {
    if let coreAudio {
      return coreAudio.outputChannelCount(deviceID)
    }
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioDevicePropertyStreamConfiguration,
      mScope: kAudioObjectPropertyScopeOutput,
      mElement: kAudioObjectPropertyElementMain
    )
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

  private func supportsOutputVolumeOnElement(
    _ deviceID: AudioDeviceID, element: AudioObjectPropertyElement
  ) -> Bool {
    if let coreAudio {
      return coreAudio.supportsOutputVolumeOnElement(deviceID, element)
    }
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioDevicePropertyVolumeScalar,
      mScope: kAudioObjectPropertyScopeOutput,
      mElement: element
    )
    guard AudioObjectHasProperty(deviceID, &address) else { return false }
    var settable: DarwinBoolean = false
    guard AudioObjectIsPropertySettable(deviceID, &address, &settable) == noErr else {
      return false
    }
    return settable.boolValue
  }

  private func readOutputVolume(deviceID: AudioDeviceID, element: AudioObjectPropertyElement)
    -> Float?
  {
    if let coreAudio {
      return coreAudio.readOutputVolume(deviceID, element)
    }
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioDevicePropertyVolumeScalar,
      mScope: kAudioObjectPropertyScopeOutput,
      mElement: element
    )
    var volume: Float32 = 0
    var size = UInt32(MemoryLayout<Float32>.size)
    guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &volume) == noErr else {
      return nil
    }
    return volume
  }

  private func setOutputVolume(
    _ volume: Float, deviceID: AudioDeviceID, element: AudioObjectPropertyElement
  ) -> OSStatus {
    if let coreAudio {
      return coreAudio.setOutputVolume(volume, deviceID, element)
    }
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioDevicePropertyVolumeScalar,
      mScope: kAudioObjectPropertyScopeOutput,
      mElement: element
    )
    var value = volume
    return AudioObjectSetPropertyData(
      deviceID, &address, 0, nil,
      UInt32(MemoryLayout<Float32>.size), &value
    )
  }

  private func installOutputDeviceListener() {
    guard defaultOutputDeviceListener == nil else { return }

    let address = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyDefaultOutputDevice,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
    let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
      Task { @MainActor [weak self] in
        self?.handleOutputDeviceChanged()
      }
    }
    let listener = OutputVolumeDuckerListenerRegistration(
      objectID: AudioObjectID(kAudioObjectSystemObject),
      address: address,
      queue: .main,
      block: block
    )
    defaultOutputDeviceListener = listener
    addPropertyListener(listener)
  }

  private func removeOutputDeviceListener() {
    guard let listener = defaultOutputDeviceListener else { return }
    removePropertyListener(listener)
    defaultOutputDeviceListener = nil
  }

  private func addPropertyListener(_ listener: OutputVolumeDuckerListenerRegistration) {
    if let coreAudio {
      coreAudio.addPropertyListener(listener)
      return
    }
    var address = listener.address
    AudioObjectAddPropertyListenerBlock(listener.objectID, &address, listener.queue, listener.block)
  }

  private func removePropertyListener(_ listener: OutputVolumeDuckerListenerRegistration) {
    if let coreAudio {
      coreAudio.removePropertyListener(listener)
      return
    }
    var address = listener.address
    AudioObjectRemovePropertyListenerBlock(listener.objectID, &address, listener.queue, listener.block)
  }
}
