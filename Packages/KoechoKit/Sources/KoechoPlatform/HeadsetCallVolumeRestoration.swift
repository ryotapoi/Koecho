import CoreAudio

@MainActor
final class HeadsetCallVolumeRestoration {
  private let deviceID: AudioDeviceID
  private let coreAudio: OutputVolumeDuckerCoreAudio
  private var volumes: [AudioObjectPropertyElement: Float] = [:]
  private var listener: OutputVolumeDuckerListenerRegistration?

  init(deviceID: AudioDeviceID, coreAudio: OutputVolumeDuckerCoreAudio) {
    self.deviceID = deviceID
    self.coreAudio = coreAudio
  }

  isolated deinit {
    removeListener()
  }

  func wait(toRestore volumes: [AudioObjectPropertyElement: Float]) {
    self.volumes = volumes
    guard !volumes.isEmpty, listener == nil else { return }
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
    guard !volumes.isEmpty, coreAudio.isHeadsetInCallMode(deviceID) else { return }
    for (element, volume) in volumes {
      _ = coreAudio.setOutputVolume(volume, deviceID, element)
    }
    volumes = [:]
    removeListener()
  }

  private func removeListener() {
    guard let listener else { return }
    coreAudio.removePropertyListener(listener)
    self.listener = nil
  }
}
