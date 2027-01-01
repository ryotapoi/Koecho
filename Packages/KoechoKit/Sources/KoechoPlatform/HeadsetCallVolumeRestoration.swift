import CoreAudio

@MainActor
final class HeadsetCallVolumeRestoration {
  private struct PendingVolume {
    let target: Float
    let disconnectedChange: DisconnectedOutputChanges.Volume?
  }

  private struct PendingRestoration {
    var volumes: [AudioObjectPropertyElement: PendingVolume] = [:]
    var shouldUnmute = false

    var isEmpty: Bool { volumes.isEmpty && !shouldUnmute }

    var disconnectedChanges: DisconnectedOutputChanges {
      DisconnectedOutputChanges(
        volumes: volumes.compactMapValues(\.disconnectedChange), shouldUnmute: shouldUnmute)
    }
  }

  private let deviceID: AudioDeviceID
  let deviceUID: String?
  private let coreAudio: OutputVolumeDuckerCoreAudio
  private var pending = PendingRestoration()
  private var listener: OutputVolumeDuckerListenerRegistration?

  var disconnectedChanges: DisconnectedOutputChanges { pending.disconnectedChanges }

  init(deviceID: AudioDeviceID, coreAudio: OutputVolumeDuckerCoreAudio) {
    self.deviceID = deviceID
    self.coreAudio = coreAudio
    deviceUID = coreAudio.deviceUID(deviceID)
  }

  isolated deinit {
    removeListener()
  }

  func wait(
    toRestore volumes: [AudioObjectPropertyElement: Float],
    disconnectedChanges: DisconnectedOutputChanges
  ) {
    for (element, volume) in volumes {
      let disconnectedChange = disconnectedChanges.volumes[element]
        ?? pending.volumes[element]?.disconnectedChange
      pending.volumes[element] = PendingVolume(
        target: volume, disconnectedChange: disconnectedChange)
    }
    pending.shouldUnmute = pending.shouldUnmute || disconnectedChanges.shouldUnmute
    guard !pending.isEmpty, listener == nil else { return }
    let listener = OutputVolumeDuckerListenerRegistration(
      objectID: deviceID,
      address: AudioObjectPropertyAddress(
        mSelector: kAudioObjectPropertySelectorWildcard,
        mScope: kAudioObjectPropertyScopeWildcard,
        mElement: kAudioObjectPropertyElementWildcard),
      queue: .main
    ) { [weak self] _, _ in
      Task { @MainActor [weak self] in self?.applyWithMainOutputVolume() }
    }
    self.listener = listener
    coreAudio.addPropertyListener(listener)
  }

  func applyWithMainOutputVolume() {
    guard !pending.isEmpty, coreAudio.supportsMainOutputVolume(deviceID) else { return }
    for (element, volume) in pending.volumes {
      guard coreAudio.setOutputVolume(volume.target, deviceID, element) == noErr else { continue }
      pending.volumes[element] = nil
    }
    if pending.shouldUnmute, coreAudio.setMute(false, deviceID) == noErr {
      pending.shouldUnmute = false
    }
    if pending.isEmpty { removeListener() }
  }

  private func removeListener() {
    guard let listener else { return }
    coreAudio.removePropertyListener(listener)
    self.listener = nil
  }
}
