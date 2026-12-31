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
  private let level: Float
  private let effect: Effect
  private let coreAudio: OutputVolumeDuckerCoreAudio
  private let originalVolumes: Volumes
  private let loweredVolumes: Volumes
  private let switchesToCallMode: Bool

  private var isLowered = false
  private var isCapturing = false
  private var isMuted = false
  private var originalCallVolumes: Volumes = [:]
  private(set) var isRestored = false
  private(set) var transition: Task<Void, Never>?

  init?(
    deviceID: AudioDeviceID, level: Float, effect: Effect, coreAudio: OutputVolumeDuckerCoreAudio
  ) {
    let volumes = coreAudio.outputVolumes(of: deviceID)
    guard !volumes.isEmpty else { return nil }
    self.deviceID = deviceID
    self.level = level
    self.effect = effect
    self.coreAudio = coreAudio
    originalVolumes = volumes
    let floor = effect == .muteThroughHeadsetSwitch ? 0 : level
    loweredVolumes = volumes.mapValues { min($0, floor) }
    switchesToCallMode = effect != .lower && !coreAudio.isHeadsetInCallMode(deviceID)
  }

  func lower() {
    guard !isLowered else { return }
    isLowered = true
    isRestored = false
    beginTransition()
  }

  func restore() {
    guard isLowered else { return }
    isLowered = false
    endCapture()
    beginTransition()
  }

  func restoreImmediately() {
    transition?.cancel()
    endCapture()
    write(originalVolumes)
    unmute()
    isRestored = true
  }

  func captureWillStart() async {
    guard isLowered, switchesToCallMode, !isInCallMode else { return }
    await transition?.value
  }

  func captureDidStart() {
    guard isLowered, effect != .lower else { return }
    transition?.cancel()
    isCapturing = true
    if effect == .muteThroughHeadsetSwitch {
      mute()
      return
    }
    if switchesToCallMode, originalCallVolumes.isEmpty, isInCallMode {
      originalCallVolumes = coreAudio.outputVolumes(of: deviceID)
      write(originalCallVolumes.mapValues { min($0, level) })
    }
    unmute()
  }

  func captureWillStop() {
    guard isCapturing else { return }
    endCapture()
    beginTransition()
  }

  private var isInCallMode: Bool { coreAudio.isHeadsetInCallMode(deviceID) }

  private func endCapture() {
    isCapturing = false
    guard !originalCallVolumes.isEmpty else { return }
    mute()
    write(originalCallVolumes)
    originalCallVolumes = [:]
  }

  private func beginTransition() {
    transition?.cancel()
    transition = Task { [weak self] in
      try? await self?.settle()
    }
  }

  private func settle() async throws {
    if switchesToCallMode, isInCallMode {
      try await waitForPlaybackMode()
      mute()
      try await coreAudio.sleep(.milliseconds(100))
      write(loweredVolumes)
    }
    if isLowered {
      try await fade(to: loweredVolumes, steps: 16, interval: .milliseconds(20)) { $0 }
      if effect == .muteThroughHeadsetSwitch { mute() } else { unmute() }
    } else {
      unmute()
      try await fade(to: originalVolumes, steps: 22, interval: .milliseconds(25)) {
        self.effect == .lower ? $0 : $0.squareRoot()
      }
      isRestored = true
    }
  }

  private func waitForPlaybackMode() async throws {
    for _ in 0..<100 {
      guard isInCallMode else { return }
      try await coreAudio.sleep(.milliseconds(20))
    }
    guard isInCallMode else { return }
    logger.info("Headset stays in call mode because another process is using it")
    unmute()
    while isInCallMode {
      try await coreAudio.sleep(.milliseconds(500))
    }
  }

  private func fade(
    to target: Volumes, steps: Int, interval: Duration, progress: (Float) -> Float
  ) async throws {
    let start = coreAudio.outputVolumes(of: deviceID)
    let changes = target.filter { start[$0.key] != $0.value }
    guard !changes.isEmpty else { return }
    for step in 1..<steps {
      try await coreAudio.sleep(interval)
      let fraction = progress(Float(step) / Float(steps))
      for (element, volume) in changes {
        let from = start[element] ?? volume
        _ = coreAudio.setOutputVolume(from + (volume - from) * fraction, deviceID, element)
      }
    }
    try await coreAudio.sleep(interval)
    write(changes)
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
    isMuted = true
    let status = coreAudio.setMute(true, deviceID)
    if status != noErr {
      logger.warning("Failed to mute device \(self.deviceID) (status \(status))")
    }
  }

  private func unmute() {
    guard isMuted else { return }
    isMuted = false
    let status = coreAudio.setMute(false, deviceID)
    if status != noErr {
      logger.warning("Failed to unmute device \(self.deviceID) (status \(status))")
    }
  }
}
