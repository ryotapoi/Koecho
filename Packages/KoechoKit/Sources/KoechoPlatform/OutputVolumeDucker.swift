import AudioToolbox
import CoreAudio
import KoechoCore
import Observation
import os

@MainActor
public protocol VolumeDucking {
  func duck()
  func restore()
  func finishRestoring() async
  func captureWillStart() async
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

@MainActor @Observable
public final class OutputVolumeDucker: VolumeDucking {
  private let logger = Logger(subsystem: Logger.koechoSubsystem, category: "OutputVolumeDucker")
  private let settings: VolumeDuckingSettings
  private let voiceInput: VoiceInputSettings
  @ObservationIgnored private let coreAudio: OutputVolumeDuckerCoreAudio

  public private(set) var isDucked = false

  @ObservationIgnored private var isCapturing = false
  @ObservationIgnored private var keepsHeadsetVolume = false
  @ObservationIgnored private var restoredForMicrophoneUse = false
  @ObservationIgnored private var cancelMicrophoneObservation: (@MainActor () -> Void)?
  @ObservationIgnored private var lowerings: [AudioDeviceID: OutputVolumeLowering] = [:]
  @ObservationIgnored private var callVolumeRestorations:
    [AudioDeviceID: HeadsetCallVolumeRestoration] = [:]
  @ObservationIgnored private var defaultOutputDeviceListener:
    OutputVolumeDuckerListenerRegistration?

  public convenience init(settings: VolumeDuckingSettings, voiceInput: VoiceInputSettings) {
    self.init(settings: settings, voiceInput: voiceInput, coreAudio: .live)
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
    cancelMicrophoneObservation?()
    removeOutputDeviceListener()
    for lowering in lowerings.values where !lowering.isRestored { lowering.restoreImmediately() }
  }

  public func duck() {
    guard settings.isVolumeDuckingEnabled, !isDucked else { return }

    installOutputDeviceListener()
    isDucked = true
    lowerDefaultOutput()
    if settings.keepsVolumeWhileMicrophoneInUse {
      cancelMicrophoneObservation = coreAudio.observeMicrophoneUsage { [weak self] in
        self?.restoreForMicrophoneUseIfNeeded()
      }
    }
  }

  public func restore() {
    guard isDucked else { return }

    cancelMicrophoneObservation?()
    cancelMicrophoneObservation = nil
    removeOutputDeviceListener()
    isDucked = false
    restoredForMicrophoneUse = false
    isCapturing = false
    for lowering in lowerings.values { lowering.restore() }
  }

  public func finishRestoring() async {
    let transitions = lowerings.values.filter { !$0.isRestored }.compactMap(\.transition)
    guard !transitions.isEmpty else { return }
    let restoration = Task { for transition in transitions { await transition.value } }
    if case .timedOut = await TaskTimeout.wait(restoration, seconds: 3) {
      logger.warning("Timed out waiting for output volume restoration")
    }
  }

  public func captureWillStart() async {
    restoreForMicrophoneUseIfNeeded()
    if isDucked, !restoredForMicrophoneUse, let deviceID = coreAudio.defaultOutputDeviceID() {
      if let effect = effect(on: deviceID), !keepsHeadsetVolume {
        lowerings[deviceID]?.change(to: effect)
      } else {
        lowerDefaultOutput()
      }
    }
    for lowering in lowerings.values { await lowering.captureWillStart() }
  }

  public func captureDidStart() {
    isCapturing = true
    for lowering in lowerings.values { lowering.captureDidStart() }
  }

  public func captureWillStop() {
    isCapturing = false
    for lowering in lowerings.values { lowering.captureWillStop() }
  }

  func handleOutputDeviceChanged() {
    guard isDucked else { return }

    restoreForMicrophoneUseIfNeeded()
    let current = coreAudio.defaultOutputDeviceID()
    for (deviceID, lowering) in lowerings where deviceID != current { lowering.restore() }
    lowerDefaultOutput()
  }

  private func restoreForMicrophoneUseIfNeeded() {
    guard isDucked, !restoredForMicrophoneUse, settings.keepsVolumeWhileMicrophoneInUse,
      lowerings.values.contains(where: \.isLowered), coreAudio.isMicrophoneActiveInAnotherProcess()
    else { return }

    restoredForMicrophoneUse = true
    for lowering in lowerings.values { lowering.restore() }
  }

  private func lowerDefaultOutput() {
    guard !restoredForMicrophoneUse else { return }
    lowerings = lowerings.filter { !$0.value.isRestored }
    guard let deviceID = coreAudio.defaultOutputDeviceID() else {
      logger.info("No default output device")
      return
    }
    let existing = lowerings[deviceID]
    guard let effect = effect(on: deviceID) else {
      keepsHeadsetVolume = true
      existing?.restore()
      return
    }
    keepsHeadsetVolume = false
    if settings.keepsVolumeWhileMicrophoneInUse, coreAudio.isMicrophoneActiveInAnotherProcess() {
      logger.info("Kept output volume because another process is using a microphone")
      return
    }

    if effect != .lower, existing == nil {
      guard !isCapturing, !coreAudio.isMuted(deviceID) else { return }
    }
    let callVolumeRestoration =
      callVolumeRestorations[deviceID]
      ?? HeadsetCallVolumeRestoration(deviceID: deviceID, coreAudio: coreAudio)
    callVolumeRestorations[deviceID] = callVolumeRestoration
    guard
      let lowering = existing
        ?? OutputVolumeLowering(
          deviceID: deviceID, coreAudio: coreAudio, callVolumeRestoration: callVolumeRestoration)
    else {
      logger.info("Output device does not support volume control")
      return
    }
    lowerings[deviceID] = lowering
    lowering.lower(to: settings.volumeDuckingLevel, effect: effect)
    if isCapturing { lowering.captureDidStart() }
  }

  private func effect(on deviceID: AudioDeviceID) -> OutputVolumeLowering.Effect? {
    guard coreAudio.isHeadsetWithMicrophone(deviceID, voiceInput.audioInputDeviceUID) else {
      return .lower
    }
    return switch settings.headsetDucking {
    case .keep: nil
    case .mute: .muteThroughHeadsetSwitch
    case .lower: .lowerThroughHeadsetSwitch
    }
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
    coreAudio.addPropertyListener(listener)
  }

  private func removeOutputDeviceListener() {
    guard let listener = defaultOutputDeviceListener else { return }
    coreAudio.removePropertyListener(listener)
    defaultOutputDeviceListener = nil
  }
}
