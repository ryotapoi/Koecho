import CoreAudio

@MainActor
final class HeadsetCallVolumeRestoration {
  private let deviceID: AudioDeviceID
  let deviceUID: String?
  private let coreAudio: OutputVolumeDuckerCoreAudio
  private var volumes: [AudioObjectPropertyElement: Float] = [:]
  private var isUnmuting = false
  private(set) var disconnectedChanges = DisconnectedOutputChanges()
  private var listener: OutputVolumeDuckerListenerRegistration?

  init(deviceID: AudioDeviceID, coreAudio: OutputVolumeDuckerCoreAudio) {
    self.deviceID = deviceID
    self.coreAudio = coreAudio
    deviceUID = coreAudio.deviceUID(deviceID)
  }

  isolated deinit {
    removeListener()
  }

  func wait(
    toRestore volumes: [AudioObjectPropertyElement: Float], unmuting: Bool,
    disconnectedChanges: DisconnectedOutputChanges
  ) {
    self.disconnectedChanges.merge(disconnectedChanges)
    self.volumes.merge(volumes) { $1 }
    isUnmuting = isUnmuting || unmuting
    guard isWaiting, listener == nil else { return }
    let listener = OutputVolumeDuckerListenerRegistration(
      objectID: deviceID,
      address: AudioObjectPropertyAddress(
        mSelector: kAudioObjectPropertySelectorWildcard,
        mScope: kAudioObjectPropertyScopeWildcard,
        mElement: kAudioObjectPropertyElementWildcard),
      queue: .main
    ) { [weak self] _, _ in
      Task { @MainActor [weak self] in self?.applyInCallMode() }
    }
    self.listener = listener
    coreAudio.addPropertyListener(listener)
  }

  func applyInCallMode() {
    guard isWaiting, coreAudio.isHeadsetInCallMode(deviceID) else { return }
    for (element, volume) in volumes {
      guard coreAudio.setOutputVolume(volume, deviceID, element) == noErr else { continue }
      volumes[element] = nil
      disconnectedChanges.volumes[element] = nil
    }
    if isUnmuting, coreAudio.setMute(false, deviceID) == noErr {
      isUnmuting = false
      disconnectedChanges.shouldUnmute = false
    }
    if !isWaiting { removeListener() }
  }

  private var isWaiting: Bool { !volumes.isEmpty || isUnmuting }

  private func removeListener() {
    guard let listener else { return }
    coreAudio.removePropertyListener(listener)
    self.listener = nil
  }
}
