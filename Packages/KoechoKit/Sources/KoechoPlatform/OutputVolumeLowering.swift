import CoreAudio
import KoechoCore
import os

@MainActor
final class OutputVolumeLowering {
  typealias Volumes = [AudioObjectPropertyElement: Float]

  enum Effect {
    case lower
    case lowerThroughHeadsetSwitch
    case muteThroughHeadsetSwitch
  }

  private let logger = Logger(subsystem: Logger.koechoSubsystem, category: "OutputVolumeLowering")
  private let deviceID: AudioDeviceID
  private let coreAudio: OutputVolumeDuckerCoreAudio
  private let originalVolumes: Volumes
  private let startedInPlaybackMode: Bool
  private let callVolumeRestoration: HeadsetCallVolumeRestoration

  private var level: Float = 1
  private var effect = Effect.lower
  private var loweredElements: Set<AudioObjectPropertyElement> = []
  private var isLowered = false
  private var isCapturing = false
  private var isMuted = false
  private var leavesCallMuted = false
  private var originalCallVolumes: Volumes = [:]
  private(set) var isRestored = false
  private(set) var transition: Task<Void, Never>?
  private var transitionOwner = AsyncOperationOwner()

  init?(
    deviceID: AudioDeviceID, coreAudio: OutputVolumeDuckerCoreAudio,
    callVolumeRestoration: HeadsetCallVolumeRestoration
  ) {
    callVolumeRestoration.applyInCallMode()
    let volumes = coreAudio.outputVolumes(of: deviceID)
    guard !volumes.isEmpty else { return nil }
    self.deviceID = deviceID
    self.coreAudio = coreAudio
    self.callVolumeRestoration = callVolumeRestoration
    originalVolumes = volumes
    startedInPlaybackMode = !coreAudio.isHeadsetInCallMode(deviceID)
  }

  func lower(to level: Float, effect: Effect) {
    guard !isLowered else { return }
    self.level = level
    isLowered = true
    isRestored = false
    apply(effect)
  }

  func change(to effect: Effect) {
    guard isLowered, effect != self.effect else { return }
    apply(effect)
  }

  private func apply(_ effect: Effect) {
    self.effect = effect
    loweredElements.formUnion(originalVolumes.filter { $0.value > floor }.keys)
    beginTransition { try await $0.settle($1) }
  }

  func restore() {
    guard isLowered else { return }
    isLowered = false
    endCapture()
    beginTransition { try await $0.settle($1) }
  }

  func restoreImmediately() {
    cancelTransition()
    endCapture()
    write(originalVolumes.filter { loweredElements.contains($0.key) })
    unmute()
    isRestored = true
  }

  func captureWillStart() async {
    guard !isLowered, !isRestored, startedInPlaybackMode, !isInCallMode else { return }
    await transition?.value
  }

  func captureDidStart() {
    guard isLowered, effect != .lower else { return }
    cancelTransition()
    isCapturing = true
    guard startedInPlaybackMode, !isInCallMode else {
      adjustCallVolumes()
      return
    }
    beginTransition { lowering, token in
      try await lowering.fadeDown(token)
      if lowering.effect == .muteThroughHeadsetSwitch { lowering.mute() }
      try await lowering.waitForMode(call: true, token)
      lowering.adjustCallVolumes()
    }
  }

  func captureWillStop() {
    guard isCapturing else { return }
    endCapture()
    beginTransition { try await $0.settle($1) }
  }

  private var floor: Float { effect == .muteThroughHeadsetSwitch ? 0 : level }
  private var loweredVolumes: Volumes { originalVolumes.mapValues { min($0, floor) } }
  private var isInCallMode: Bool { coreAudio.isHeadsetInCallMode(deviceID) }

  private func adjustCallVolumes() {
    guard effect == .lowerThroughHeadsetSwitch else {
      mute()
      return
    }
    if startedInPlaybackMode, originalCallVolumes.isEmpty, isInCallMode {
      callVolumeRestoration.applyInCallMode()
      originalCallVolumes = coreAudio.outputVolumes(of: deviceID)
      write(originalCallVolumes.mapValues { min($0, level) })
    }
    unmute()
  }

  private func endCapture() {
    isCapturing = false
    guard !originalCallVolumes.isEmpty else { return }
    mute()
    write(originalCallVolumes)
    originalCallVolumes = [:]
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
    if startedInPlaybackMode, isInCallMode {
      if isMuted { try await unmuteBeforeCallModeEnds(token) }
      try await waitForPlaybackMode(token)
      mute()
      try await pause(.milliseconds(100), token)
      write(loweredVolumes)
    }
    if isLowered {
      try await fadeDown(token)
      if effect == .muteThroughHeadsetSwitch { mute() } else { unmute() }
    } else {
      unmute()
      try await fade(to: originalVolumes, steps: 22, interval: .milliseconds(25), token) {
        self.effect == .lower ? $0 : $0.squareRoot()
      }
      transitionOwner.applyIfCurrent(token) {
        if !isInCallMode {
          callVolumeRestoration.wait(
            toRestore: startedInPlaybackMode
              ? [:] : originalVolumes.filter { loweredElements.contains($0.key) },
            unmuting: leavesCallMuted)
        }
        isRestored = true
      }
    }
  }

  private func unmuteBeforeCallModeEnds(_ token: AsyncOperationToken) async throws {
    try await pause(.milliseconds(120), token)
    if isInCallMode { unmute() }
  }

  private func waitForMode(call: Bool, _ token: AsyncOperationToken) async throws {
    for _ in 0..<100 where isInCallMode != call {
      try await pause(.milliseconds(20), token)
    }
  }

  private func waitForPlaybackMode(_ token: AsyncOperationToken) async throws {
    try await waitForMode(call: false, token)
    guard isInCallMode else { return }
    logger.info("Headset stays in call mode because another process is using it")
    unmute()
    while isInCallMode {
      try await pause(.milliseconds(500), token)
    }
  }

  private func fadeDown(_ token: AsyncOperationToken) async throws {
    let steps = effect == .lower ? 16 : 6
    try await fade(to: loweredVolumes, steps: steps, interval: .milliseconds(20), token) { $0 }
  }

  private var headsetSwitchedDuringFade: Bool {
    isCapturing && startedInPlaybackMode && isInCallMode
  }

  private func fade(
    to target: Volumes, steps: Int, interval: Duration, _ token: AsyncOperationToken,
    progress: (Float) -> Float
  ) async throws {
    let start = coreAudio.outputVolumes(of: deviceID)
    let changes = target.filter { loweredElements.contains($0.key) && start[$0.key] != $0.value }
    guard !changes.isEmpty else { return }
    for step in 1..<steps {
      try await pause(interval, token)
      if headsetSwitchedDuringFade { return }
      let fraction = progress(Float(step) / Float(steps))
      for (element, volume) in changes {
        let from = start[element] ?? volume
        _ = coreAudio.setOutputVolume(from + (volume - from) * fraction, deviceID, element)
      }
    }
    try await pause(interval, token)
    if !headsetSwitchedDuringFade { write(changes) }
  }

  private func write(_ volumes: Volumes) {
    for (element, volume) in volumes {
      let status = coreAudio.setOutputVolume(volume, deviceID, element)
      if status == noErr {
        logger.info("Set output volume of device \(self.deviceID), element \(element) to \(volume)")
      } else {
        logger.warning(
          "Failed to set output volume of device \(self.deviceID), element \(element) (status \(status))"
        )
      }
    }
  }

  private func mute() {
    if isInCallMode {
      callVolumeRestoration.applyInCallMode()
      leavesCallMuted = true
    }
    isMuted = true
    let status = coreAudio.setMute(true, deviceID)
    if status != noErr {
      logger.warning("Failed to mute device \(self.deviceID) (status \(status))")
    }
  }

  private func unmute() {
    guard isMuted || (leavesCallMuted && isInCallMode) else { return }
    isMuted = false
    if isInCallMode { leavesCallMuted = false }
    let status = coreAudio.setMute(false, deviceID)
    if status != noErr {
      logger.warning("Failed to unmute device \(self.deviceID) (status \(status))")
    }
  }
}
