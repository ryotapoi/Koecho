import CoreAudio
import KoechoCore
import os

enum OutputVolumeMode {
  case channels
  case main
}

struct DisconnectedOutputChanges {
  struct Volume {
    let original: Float
    let written: Float
    let observed: Float?
    let previousFadeStep: Float?

    func matchesPreviousFadeStep(_ current: Float) -> Bool {
      guard let previousFadeStep else { return false }
      return abs(current - previousFadeStep) < 0.001
    }

    func stillMatches(_ current: Float) -> Bool {
      if let observed {
        return abs(current - written) < 0.001 || abs(current - observed) < 0.001
      }
      return abs(current - written) <= 1.0 / 32
    }
  }

  var volumes: [AudioObjectPropertyElement: Volume] = [:]
  var shouldUnmute = false

  var isEmpty: Bool { volumes.isEmpty && !shouldUnmute }

  mutating func merge(_ newer: Self) {
    volumes.merge(newer.volumes) { _, latest in latest }
    shouldUnmute = shouldUnmute || newer.shouldUnmute
  }
}

@MainActor
final class OutputVolumeLowering {
  typealias Volumes = [AudioObjectPropertyElement: Float]

  enum Effect {
    case lower
    case lowerThroughHeadsetSwitch
    case muteThroughHeadsetSwitch
  }

  private let logger = Logger(subsystem: Logger.koechoSubsystem, category: "OutputVolumeLowering")
  private static let lowestAudibleCallVolume: Float = 0.07

  private let deviceID: AudioDeviceID
  let deviceUID: String?
  private let coreAudio: OutputVolumeDuckerCoreAudio
  private var startingModeRestoreVolumes: Volumes
  private var lastWrittenStartingModeVolumes: Volumes = [:]
  private var previousUnconfirmedChannelFadeVolumes: Volumes = [:]
  private var observedWrittenVolumes: Volumes = [:]
  private let startedWithChannelVolumes: Bool
  private let isBluetoothOutput: Bool
  private let callVolumeRestoration: HeadsetCallVolumeRestoration
  private let recoverCallVolumes: @MainActor (Bool) -> Volumes

  private var level: Float = 1
  private var effect = Effect.lower
  private var loweredElements: Set<AudioObjectPropertyElement> = []
  private var isLowered = false
  private var isCapturing = false
  private var isMuted = false
  private var userMutedStartingMode = false
  private var leavesCallMuted = false
  private var leavesPlaybackMuted = false
  private var originalCallVolumes: Volumes = [:]
  private var lastWrittenSwitchedCallVolumes: Volumes = [:]
  private var settledVolumes: Volumes = [:]
  private var userChoseCallVolume = false
  private var settledMuted = false
  private var userUnmuted = false
  private var muteListener: OutputVolumeDuckerListenerRegistration?
  private var failedFadeRestoration = DisconnectedOutputChanges()
  private(set) var isRestored = false
  var tracksDisconnection: Bool { !isRestored || !failedFadeRestoration.isEmpty }
  private(set) var transition: Task<Void, Never>?
  private var transitionOwner = AsyncOperationOwner()

  init?(
    deviceID: AudioDeviceID, coreAudio: OutputVolumeDuckerCoreAudio,
    callVolumeRestoration: HeadsetCallVolumeRestoration,
    reconnectingVolumes: Volumes,
    recoverCallVolumes: @escaping @MainActor (Bool) -> Volumes
  ) {
    callVolumeRestoration.applyWithMainOutputVolume()
    let volumes = coreAudio.outputVolumes(of: deviceID)
    guard !volumes.isEmpty else { return nil }
    self.deviceID = deviceID
    self.coreAudio = coreAudio
    self.callVolumeRestoration = callVolumeRestoration
    self.recoverCallVolumes = recoverCallVolumes
    deviceUID = coreAudio.deviceUID(deviceID)
    isBluetoothOutput = coreAudio.isBluetoothOutput(deviceID)
    let pendingCallVolumes = coreAudio.supportsMainOutputVolume(deviceID)
      ? callVolumeRestoration.takeVolumesForLowering() : [:]
    let recoveringVolumes = reconnectingVolumes.merging(pendingCallVolumes) { _, original in original }
    startingModeRestoreVolumes = volumes.merging(recoveringVolumes) { _, original in original }
    lastWrittenStartingModeVolumes = volumes.filter { recoveringVolumes[$0.key] != nil }
    loweredElements = Set(recoveringVolumes.keys)
    startedWithChannelVolumes = !coreAudio.supportsMainOutputVolume(deviceID)
  }

  func lower(to level: Float, effect: Effect) {
    guard !isLowered else { return }
    self.level = level
    isLowered = true
    isRestored = false
    userChoseCallVolume = false
    userUnmuted = false
    apply(effect)
  }

  func change(to effect: Effect) {
    guard isLowered, effect != self.effect else { return }
    noticeUnmuteByUser()
    keepVolumesChosenByUser()
    apply(effect)
  }

  private func apply(_ effect: Effect) {
    if isInStartingMode, !isMuted, !leftCurrentModeMuted {
      userMutedStartingMode = coreAudio.isMuted(deviceID)
    }
    self.effect = effect
    if staysMuted { observeMute() } else { stopObservingMute() }
    loweredElements.formUnion(startingModeRestoreVolumes.filter { $0.value > floor }.keys)
    beginTransition { try await $0.settle($1) }
  }

  func restore() {
    guard isLowered else { return }
    noticeUnmuteByUser()
    stopObservingMute()
    isLowered = false
    endCapture()
    keepVolumesChosenByUser()
    beginTransition { try await $0.settle($1) }
  }

  func disconnect() -> [OutputVolumeMode: DisconnectedOutputChanges] {
    stopObservingMute()
    cancelTransition()
    let startingMode: OutputVolumeMode = startedWithChannelVolumes ? .channels : .main
    if isRestored {
      return failedFadeRestoration.isEmpty ? [:] : [startingMode: failedFadeRestoration]
    }
    let starting = disconnectedChanges(
      original: startingModeRestoreVolumes.filter { loweredElements.contains($0.key) },
      written: lastWrittenStartingModeVolumes,
      shouldUnmute: !userMutedStartingMode && (startedWithChannelVolumes ? leavesPlaybackMuted : leavesCallMuted))
    var changes = [startingMode: starting]
    if startedWithChannelVolumes {
      changes[.main] = disconnectedChanges(
        original: originalCallVolumes, written: lastWrittenSwitchedCallVolumes,
        shouldUnmute: leavesCallMuted)
    }
    return changes.filter { !$0.value.isEmpty }
  }

  private func disconnectedChanges(
    original: Volumes, written: Volumes, shouldUnmute: Bool
  ) -> DisconnectedOutputChanges {
    var changes = DisconnectedOutputChanges(shouldUnmute: shouldUnmute)
    for (element, volume) in original {
      guard let last = written[element], last != volume else { continue }
      changes.volumes[element] = .init(
        original: volume, written: last, observed: observedWrittenVolumes[element],
        previousFadeStep: previousUnconfirmedChannelFadeVolumes[element])
    }
    return changes
  }

  func restoreImmediately() {
    stopObservingMute()
    cancelTransition()
    endCapture()
    keepVolumesChosenByUser()
    write(startingModeRestoreVolumes.filter { loweredElements.contains($0.key) })
    unmute()
    isRestored = true
  }

  func captureWillStart() async {
    guard !isLowered, !isRestored, startedWithChannelVolumes, !hasMainVolume else { return }
    await transition?.value
  }

  func captureDidStart() {
    guard isLowered, effect != .lower else { return }
    noticeUnmuteByUser()
    isCapturing = true
    guard startedWithChannelVolumes else {
      adjustCallVolumes()
      return
    }
    guard !hasMainVolume else {
      let callLayoutIsNew = settledVolumes[kAudioObjectPropertyElementMain] == nil
      adjustCallVolumes()
      beginTransition { try await $0.recordSettledVolumes($1, afterCallSwitch: callLayoutIsNew) }
      return
    }
    keepVolumesChosenByUser()
    beginTransition { lowering, token in
      try await lowering.fadeDown(token)
      if lowering.staysMuted {
        lowering.mute()
        lowering.recordSettledPlaybackMute(token)
      }
      try await lowering.waitForVolumeLayout(main: true, token)
      if !lowering.hasMainVolume { try await lowering.recordSettledVolumes(token) }
      while !lowering.hasMainVolume { try await lowering.pause(.milliseconds(200), token) }
      lowering.adjustCallVolumes()
      try await lowering.recordSettledVolumes(token, afterCallSwitch: true)
    }
  }

  func captureWillStop() {
    guard isCapturing else { return }
    noticeUnmuteByUser()
    endCapture()
    keepVolumesChosenByUser()
    beginTransition { try await $0.settle($1) }
  }

  private var floor: Float {
    switch effect {
    case .lower, .lowerThroughHeadsetSwitch:
      !startedWithChannelVolumes && coreAudio.isBluetoothOutput(deviceID) ? callLevel : level
    case .muteThroughHeadsetSwitch: userUnmuted ? 1 : 0
    }
  }
  private var staysMuted: Bool { effect == .muteThroughHeadsetSwitch && !userUnmuted }
  private var callLevel: Float { level > 0 ? max(level, Self.lowestAudibleCallVolume) : 0 }
  private var loweredVolumes: Volumes { startingModeRestoreVolumes.mapValues { min($0, floor) } }
  private var hasMainVolume: Bool { coreAudio.supportsMainOutputVolume(deviceID) }
  private var isInStartingMode: Bool { hasMainVolume != startedWithChannelVolumes }
  private var leftCurrentModeMuted: Bool {
    hasMainVolume ? leavesCallMuted || callVolumeRestoration.ownsMute : leavesPlaybackMuted
  }
  private var keepsUserMute: Bool { userMutedStartingMode && isInStartingMode }

  private func recordSettledPlaybackMute(_ token: AsyncOperationToken) {
    transitionOwner.applyIfCurrent(token) {
      guard !hasMainVolume else { return }
      sampleVolumesAndMute()
    }
  }

  private func recordSettledVolumes(
    _ token: AsyncOperationToken, afterCallSwitch: Bool = false
  ) async throws {
    try await pause(.milliseconds(100), token)
    transitionOwner.applyIfCurrent(token) {
      if afterCallSwitch, isBluetoothOutput, hasMainVolume, staysMuted, !coreAudio.isMuted(deviceID) {
        mute()
      }
      sampleVolumesAndMute()
    }
  }

  private func sampleVolumesAndMute() {
    let current = coreAudio.outputVolumes(of: deviceID)
    for element in current.keys { previousUnconfirmedChannelFadeVolumes[element] = nil }
    settledVolumes.merge(current) { settled, _ in settled }
    observedWrittenVolumes.merge(current) { firstReadback, _ in firstReadback }
    settledMuted = coreAudio.isMuted(deviceID)
  }

  private func noticeUnmuteByUser() {
    guard isLowered, staysMuted, isMuted, settledMuted, !coreAudio.isMuted(deviceID) else { return }
    let currentVolumes = coreAudio.outputVolumes(of: deviceID)
    guard !currentVolumes.isEmpty,
      currentVolumes.keys.allSatisfy({ settledVolumes[$0] != nil })
    else { return }
    userUnmuted = true
    isMuted = false
    if hasMainVolume {
      leavesCallMuted = false
      callVolumeRestoration.takeMute()
    } else {
      leavesPlaybackMuted = false
    }
    if isInStartingMode {
      let volumesToRestore = startingModeRestoreVolumes.filter { element, _ in
        loweredElements.contains(element) && currentVolumes[element] == 0
          && settledVolumes[element] == 0
      }
      write(volumesToRestore)
      let restoredVolumes = coreAudio.outputVolumes(of: deviceID)
      for element in volumesToRestore.keys {
        settledVolumes[element] = restoredVolumes[element]
      }
    }
    stopObservingMute()
  }

  private func observeMute() {
    guard muteListener == nil else { return }
    let listener = OutputVolumeDuckerListenerRegistration(
      objectID: deviceID,
      address: OutputVolumeDuckerCoreAudio.outputAddress(kAudioDevicePropertyMute),
      queue: .main
    ) { [weak self] _, _ in
      Task { @MainActor [weak self] in self?.noticeUnmuteByUser() }
    }
    muteListener = listener
    coreAudio.addPropertyListener(listener)
  }

  private func stopObservingMute() {
    guard let muteListener else { return }
    self.muteListener = nil
    coreAudio.removePropertyListener(muteListener)
  }

  private func volumeChosenByUser(
    on element: AudioObjectPropertyElement, insteadOf written: Float
  ) -> Float? {
    guard let settled = settledVolumes[element],
      let current = coreAudio.outputVolumes(of: deviceID)[element]
    else { return nil }
    if current == 0 { return settled > 0 ? current : nil }
    guard abs(current - settled) > 0.01,
      userUnmuted || abs(current - written) > 0.03
    else { return nil }
    return current
  }

  private func keepVolumesChosenByUser() {
    for element in loweredElements {
      guard let written = lastWrittenStartingModeVolumes[element],
        let chosen = volumeChosenByUser(on: element, insteadOf: written)
      else { continue }
      startingModeRestoreVolumes[element] = chosen
      loweredElements.remove(element)
    }
    settledVolumes = [:]
    settledMuted = false
  }

  private func adjustCallVolumes() {
    if startedWithChannelVolumes, hasMainVolume, originalCallVolumes.isEmpty, !userChoseCallVolume {
      if !staysMuted { callVolumeRestoration.applyWithMainOutputVolume() }
      let lowersCallVolume = effect == .lowerThroughHeadsetSwitch
      let reconnectingVolumes = recoverCallVolumes(staysMuted || lowersCallVolume)
      let pendingCallVolumes = lowersCallVolume ? callVolumeRestoration.takeVolumesForLowering() : [:]
      let current = coreAudio.outputVolumes(of: deviceID)
      if staysMuted {
        originalCallVolumes = reconnectingVolumes
        lastWrittenSwitchedCallVolumes = current.filter { reconnectingVolumes[$0.key] != nil }
      } else if lowersCallVolume {
        originalCallVolumes = current.merging(reconnectingVolumes) { _, original in original }
          .merging(pendingCallVolumes) { _, original in original }
        write(loweredCallVolumes)
      }
    }
    if staysMuted {
      mute()
      if !callVolumeRestoration.ownsMute { callVolumeRestoration.applyWithMainOutputVolume() }
    } else {
      unmute()
    }
  }

  private var loweredCallVolumes: Volumes { originalCallVolumes.mapValues { min($0, callLevel) } }

  private func endCapture() {
    isCapturing = false
    guard !originalCallVolumes.isEmpty else { return }
    let volumesToRestore = originalCallVolumes.filter { element, _ in
      lastWrittenSwitchedCallVolumes[element].flatMap {
        volumeChosenByUser(on: element, insteadOf: $0)
      } == nil
    }
    userChoseCallVolume = volumesToRestore.count < originalCallVolumes.count
    mute()
    callVolumeRestoration.wait(
      toRestore: volumesToRestore,
      disconnectedChanges: disconnectedChanges(
        original: volumesToRestore, written: lastWrittenSwitchedCallVolumes, shouldUnmute: false))
    callVolumeRestoration.applyWithMainOutputVolume()
    originalCallVolumes = [:]
    lastWrittenSwitchedCallVolumes = [:]
  }

  private func beginTransition(
    _ body: @escaping @MainActor (OutputVolumeLowering, AsyncOperationToken) async throws -> Void
  ) {
    cancelTransition()
    let token = transitionOwner.begin()
    transition = Task { [weak self] in
      guard let self else { return }
      try? await body(self, token)
    }
  }

  private func cancelTransition() {
    transition?.cancel()
    transitionOwner.invalidate()
  }

  private func pause(_ duration: Duration, _ token: AsyncOperationToken) async throws {
    try await coreAudio.sleep(duration)
    guard transitionOwner.owns(token) else { throw CancellationError() }
  }

  private func settle(_ token: AsyncOperationToken) async throws {
    guard transitionOwner.owns(token) else { return }
    if startedWithChannelVolumes, hasMainVolume {
      if isMuted { try await unmuteBeforeCallModeEnds(token) }
      try await waitForPlaybackMode(token)
      mute()
      try await pause(.milliseconds(100), token)
      write(loweredVolumes.filter { loweredElements.contains($0.key) })
    }
    if !hasMainVolume { rememberCallMute() }
    if isLowered {
      try await fadeDown(token)
      if staysMuted { mute() } else { unmute() }
      try await recordSettledVolumes(token)
    } else {
      unmute()
      let failedElements = try await fade(
        to: startingModeRestoreVolumes, steps: 22, interval: .milliseconds(25), token
      ) { self.effect == .lower ? $0 : $0.squareRoot() }
      transitionOwner.applyIfCurrent(token) {
        if coreAudio.isBluetoothOutput(deviceID) || !hasMainVolume {
          let callVolumes = startedWithChannelVolumes
            ? [:] : startingModeRestoreVolumes.filter { loweredElements.contains($0.key) }
          callVolumeRestoration.wait(
            toRestore: callVolumes,
            disconnectedChanges: disconnectedChanges(
              original: callVolumes, written: lastWrittenStartingModeVolumes,
              shouldUnmute: false))
          callVolumeRestoration.applyWithMainOutputVolume()
        }
        if deviceUID != nil, startedWithChannelVolumes || hasMainVolume {
          failedFadeRestoration = disconnectedChanges(
            original: startingModeRestoreVolumes.filter { failedElements.contains($0.key) },
            written: lastWrittenStartingModeVolumes,
            shouldUnmute: false)
        }
        isRestored = true
      }
    }
  }

  private func unmuteBeforeCallModeEnds(_ token: AsyncOperationToken) async throws {
    try await pause(.milliseconds(120), token)
    if hasMainVolume { unmute() }
  }

  private func waitForVolumeLayout(main: Bool, _ token: AsyncOperationToken) async throws {
    for _ in 0..<100 where hasMainVolume != main {
      try await pause(.milliseconds(20), token)
    }
  }

  private func waitForPlaybackMode(_ token: AsyncOperationToken) async throws {
    try await waitForVolumeLayout(main: false, token)
    guard hasMainVolume else { return }
    logger.info("Headset stays in call mode because another process is using it")
    unmute()
    while hasMainVolume {
      try await pause(.milliseconds(500), token)
    }
  }

  private func fadeDown(_ token: AsyncOperationToken) async throws {
    let steps = effect == .lower ? 16 : 6
    _ = try await fade(to: loweredVolumes, steps: steps, interval: .milliseconds(20), token) { $0 }
  }

  private var headsetSwitchedDuringFade: Bool {
    isCapturing && startedWithChannelVolumes && hasMainVolume
  }

  private func fade(
    to target: Volumes, steps: Int, interval: Duration, _ token: AsyncOperationToken,
    progress: (Float) -> Float
  ) async throws -> Set<AudioObjectPropertyElement> {
    let tracksChannelFade = isBluetoothOutput && startedWithChannelVolumes && isLowered
    let start = coreAudio.outputVolumes(of: deviceID)
    let changes = target.filter { loweredElements.contains($0.key) && start[$0.key] != $0.value }
    guard !changes.isEmpty else { return [] }
    for step in 1..<steps {
      try await pause(interval, token)
      if headsetSwitchedDuringFade { return [] }
      let fraction = progress(Float(step) / Float(steps))
      for (element, volume) in changes {
        let from = start[element] ?? volume
        _ = setVolume(
          from + (volume - from) * fraction, on: element, tracksChannelFade: tracksChannelFade)
      }
    }
    try await pause(interval, token)
    return headsetSwitchedDuringFade ? [] : write(changes, tracksChannelFade: tracksChannelFade)
  }

  @discardableResult
  private func write(
    _ volumes: Volumes, tracksChannelFade: Bool = false
  ) -> Set<AudioObjectPropertyElement> {
    var failedElements: Set<AudioObjectPropertyElement> = []
    for (element, volume) in volumes {
      let status = setVolume(volume, on: element, tracksChannelFade: tracksChannelFade)
      if status == noErr {
        logger.info("Set output volume of device \(self.deviceID), element \(element) to \(volume)")
      } else {
        failedElements.insert(element)
        logger.warning(
          "Failed to set output volume of device \(self.deviceID), element \(element) (status \(status))"
        )
      }
    }
    return failedElements
  }

  private func setVolume(
    _ volume: Float, on element: AudioObjectPropertyElement, tracksChannelFade: Bool
  ) -> OSStatus {
    let writesStartingMode = isInStartingMode
    let status = coreAudio.setOutputVolume(volume, deviceID, element)
    guard status == noErr else { return status }
    observedWrittenVolumes[element] = nil
    if writesStartingMode {
      if lastWrittenStartingModeVolumes[element] != volume {
        previousUnconfirmedChannelFadeVolumes[element] =
          tracksChannelFade ? lastWrittenStartingModeVolumes[element] : nil
      }
      lastWrittenStartingModeVolumes[element] = volume
    } else if startedWithChannelVolumes {
      lastWrittenSwitchedCallVolumes[element] = volume
    }
    return status
  }

  private func mute() {
    guard !userUnmuted else { return }
    guard !keepsUserMute, leftCurrentModeMuted || !coreAudio.isMuted(deviceID) else { return }
    if hasMainVolume, callVolumeRestoration.ownsMute, coreAudio.isMuted(deviceID) {
      isMuted = true
      leavesCallMuted = true
      callVolumeRestoration.takeMute()
      return
    }
    let status = coreAudio.setMute(true, deviceID)
    guard status == noErr else {
      logger.warning("Failed to mute device \(self.deviceID) (status \(status))")
      return
    }
    isMuted = true
    if hasMainVolume {
      leavesCallMuted = true
      callVolumeRestoration.takeMute()
    } else {
      leavesPlaybackMuted = true
    }
  }

  private func rememberCallMute() {
    guard leavesCallMuted else { return }
    leavesCallMuted = false
    callVolumeRestoration.wait(toRestore: [:], disconnectedChanges: .init(shouldUnmute: true))
  }

  private func unmute() {
    isMuted = false
    if hasMainVolume {
      guard !keepsUserMute else { return }
      if coreAudio.isBluetoothOutput(deviceID) {
        rememberCallMute()
      } else if leavesCallMuted, coreAudio.setMute(false, deviceID) == noErr {
        leavesCallMuted = false
      }
      callVolumeRestoration.applyWithMainOutputVolume()
    } else if !keepsUserMute, leavesPlaybackMuted {
      if coreAudio.setMute(false, deviceID) == noErr { leavesPlaybackMuted = false }
    }
  }
}
