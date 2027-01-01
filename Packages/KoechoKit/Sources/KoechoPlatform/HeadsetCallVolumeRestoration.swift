import CoreAudio
import KoechoCore

@MainActor
final class HeadsetCallVolumeRestoration {
  private struct PendingVolume {
    let target: Float
    let disconnectedChange: DisconnectedOutputChanges.Volume?
    var restoredReadback: Float?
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

  private static let retryDelays: [Duration] = [
    .milliseconds(100), .milliseconds(200), .milliseconds(400),
  ]

  private let deviceID: AudioDeviceID
  let deviceUID: String?
  private let coreAudio: OutputVolumeDuckerCoreAudio
  private var pending = PendingRestoration()
  private var retry: Task<Void, Never>?
  private var retryOwner = AsyncOperationOwner()
  private var attempts = 0
  private var callLayoutSettled = false
  private var listener: OutputVolumeDuckerListenerRegistration?

  var disconnectedChanges: DisconnectedOutputChanges { pending.disconnectedChanges }

  var ownsMute: Bool { pending.shouldUnmute }

  func takeMute() {
    pending.shouldUnmute = false
    finishIfRestored()
  }

  func takeVolumesForLowering() -> [AudioObjectPropertyElement: Float] {
    let targets = pending.volumes.mapValues(\.target)
    pending.volumes.removeAll()
    finishIfRestored()
    return targets
  }

  init(deviceID: AudioDeviceID, coreAudio: OutputVolumeDuckerCoreAudio) {
    self.deviceID = deviceID
    self.coreAudio = coreAudio
    deviceUID = coreAudio.deviceUID(deviceID)
  }

  isolated deinit {
    retry?.cancel()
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
    guard !pending.isEmpty else { return }
    attempts = 0
    guard listener == nil else { return }
    let listener = OutputVolumeDuckerListenerRegistration(
      objectID: deviceID,
      address: AudioObjectPropertyAddress(
        mSelector: kAudioObjectPropertySelectorWildcard,
        mScope: kAudioObjectPropertyScopeWildcard,
        mElement: kAudioObjectPropertyElementWildcard),
      queue: .main
    ) { [weak self] _, _ in
      Task { @MainActor [weak self] in self?.outputPropertiesChanged() }
    }
    self.listener = listener
    coreAudio.addPropertyListener(listener)
  }

  private func outputPropertiesChanged() {
    guard coreAudio.supportsMainOutputVolume(deviceID) else {
      cancelRetry()
      attempts = 0
      callLayoutSettled = false
      return
    }
    guard retry == nil, attempts < Self.retryDelays.count else { return }
    applyWithMainOutputVolume()
  }

  func applyWithMainOutputVolume() {
    guard !pending.isEmpty, coreAudio.supportsMainOutputVolume(deviceID) else { return }
    for (element, var volume) in pending.volumes {
      if let restored = volume.restoredReadback,
        let current = coreAudio.readOutputVolume(deviceID, element),
        abs(current - restored) >= 0.001, volume.disconnectedChange?.stillMatches(current) != true
      {
        pending.volumes[element] = nil
      } else if coreAudio.restoreOutputVolume(volume.target, deviceID: deviceID, element: element) {
        if callLayoutSettled {
          pending.volumes[element] = nil
        } else {
          volume.restoredReadback = coreAudio.readOutputVolume(deviceID, element)
          pending.volumes[element] = volume
        }
      }
    }
    if pending.shouldUnmute, let muted = coreAudio.readOutputMute(deviceID) {
      if muted { _ = coreAudio.setMute(false, deviceID) }
      if callLayoutSettled, !muted || coreAudio.readOutputMute(deviceID) == false {
        pending.shouldUnmute = false
      }
    }
    finishIfRestored()
    guard !pending.isEmpty, retry == nil, attempts < Self.retryDelays.count else { return }
    let delay = Self.retryDelays[attempts]
    attempts += 1
    let sleep = coreAudio.sleep
    let token = retryOwner.begin()
    retry = Task { [weak self] in
      do { try await sleep(delay) } catch { return }
      guard let self else { return }
      retryOwner.applyIfCurrent(token) {
        retry = nil
        callLayoutSettled = coreAudio.supportsMainOutputVolume(deviceID)
        applyWithMainOutputVolume()
      }
    }
  }

  private func finishIfRestored() {
    guard pending.isEmpty else { return }
    callLayoutSettled = false
    cancelRetry()
    removeListener()
  }

  private func cancelRetry() {
    retry?.cancel()
    retry = nil
    retryOwner.invalidate()
  }

  private func removeListener() {
    guard let listener else { return }
    coreAudio.removePropertyListener(listener)
    self.listener = nil
  }
}
