import CoreAudio
import Foundation
import KoechoCore
import KoechoTestSupport
import Synchronization
import Testing

@testable import KoechoPlatform

@MainActor
struct OutputVolumeDuckerTests {
  private static let main = kAudioObjectPropertyElementMain
  private static let playback: [AudioObjectPropertyElement: Float] = [1: 0.75, 2: 0.7]
  private static let call: [AudioObjectPropertyElement: Float] = [main: 0.5]

  @MainActor
  private final class CoreAudioSpy {
    var deviceUIDs: [AudioDeviceID: String] = [:]
    var defaultOutputDeviceID: AudioDeviceID? = 1
    var volumes: [AudioDeviceID: [AudioObjectPropertyElement: Float]] = [:]
    var readOnlyElements: [AudioDeviceID: Set<AudioObjectPropertyElement>] = [:]
    var writeFailures: [AudioDeviceID: Set<AudioObjectPropertyElement>] = [:]
    var roundedVolumeForNextWrite: [AudioObjectPropertyElement: Float] = [:]
    var onVolumeRead: ((AudioDeviceID) -> Void)?
    var volumeStep: Float?
    var writes: [(volume: Float, deviceID: AudioDeviceID, element: AudioObjectPropertyElement)] = []
    var mutedDeviceIDs: Set<AudioDeviceID> = []
    var muteChanges: [Bool] = []
    var dropsCallRestorationWrites = false
    var dropsCallUnmuteWrites = false
    var addedListeners: [OutputVolumeDuckerListenerRegistration] = []
    var removedListeners: [OutputVolumeDuckerListenerRegistration] = []
    var onRemoveListener: (() -> Void)?
    var headsetsByMicrophoneUID: [String?: AudioDeviceID] = [:]
    var anotherProcessUsesMicrophone = false {
      didSet { onMicrophoneUsageChange?() }
    }
    private var onMicrophoneUsageChange: (@MainActor () -> Void)?
    var onSleep: ((Duration) -> Void)?
    var usesRealSleep = false
    private var otherModeVolumes: [AudioObjectPropertyElement: Float] = [:]
    private(set) var isMutedInOtherMode = false

    func connectHeadset(microphoneUID: String? = nil) {
      headsetsByMicrophoneUID = [microphoneUID: 1]
      volumes[1] = OutputVolumeDuckerTests.playback
      otherModeVolumes = OutputVolumeDuckerTests.call
    }

    func switchHeadsetMode() {
      let current = volumes[1] ?? [:]
      volumes[1] = otherModeVolumes
      otherModeVolumes = current
      let wasMuted = mutedDeviceIDs.contains(1)
      if isMutedInOtherMode { mutedDeviceIDs.insert(1) } else { mutedDeviceIDs.remove(1) }
      isMutedInOtherMode = wasMuted
    }

    func switchHeadsetModeWithStoredMute(after delay: Duration, muteDelay: Duration) {
      var previousMute = false
      switchHeadsetModeLater(after: delay, beforeSwitch: {
        previousMute = self.mutedDeviceIDs.contains(1)
      }, afterSwitch: {
        guard muteDelay > .zero else { return }
        let storedMute = self.mutedDeviceIDs.contains(1)
        self.setHeadsetMute(previousMute)
        var elapsed = Duration.zero
        self.onSleep = { duration in
          elapsed += duration
          guard elapsed >= muteDelay else { return }
          self.setHeadsetMute(storedMute)
          self.onSleep = nil
          self.notifyHeadsetMuteChanged()
        }
      })
    }

    private func setHeadsetMute(_ muted: Bool) {
      if muted { mutedDeviceIDs.insert(1) } else { mutedDeviceIDs.remove(1) }
    }

    func unmuteHeadset() {
      setHeadsetMute(false)
      notifyHeadsetMuteChanged()
    }

    private func notifyHeadsetMuteChanged() {
      for listener in addedListeners
      where listener.objectID == 1
        && listener.address.mSelector == kAudioDevicePropertyMute
        && !removedListeners.contains(where: { $0 === listener })
      {
        withUnsafePointer(to: listener.address) { listener.block(1, $0) }
      }
    }

    func switchHeadsetModeLater(
      after delay: Duration = .milliseconds(550), beforeSwitch: @escaping () -> Void = {},
      afterSwitch: (() -> Void)? = nil
    ) {
      var elapsed = Duration.zero
      onSleep = { duration in
        elapsed += duration
        guard elapsed >= delay else { return }
        self.onSleep = nil
        beforeSwitch()
        self.switchHeadsetMode()
        afterSwitch?()
      }
    }

    func notifyDeviceListChanged() {
      for listener in addedListeners
      where listener.address.mSelector == kAudioHardwarePropertyDevices
        && !removedListeners.contains(where: { $0 === listener })
      {
        withUnsafePointer(to: listener.address) { listener.block(1, $0) }
      }
    }

    func makeOperations() -> OutputVolumeDuckerCoreAudio {
      OutputVolumeDuckerCoreAudio(
        defaultOutputDeviceID: { self.defaultOutputDeviceID },
        deviceUID: { self.deviceUIDs[$0] },
        deviceIDForUID: { uid in self.deviceUIDs.first { $0.value == uid }?.key },
        outputChannelCount: { UInt32(self.volumes[$0]?.keys.max() ?? 0) },
        supportsOutputVolumeOnElement: { deviceID, element in
          self.volumes[deviceID]?[element] != nil
            && self.readOnlyElements[deviceID]?.contains(element) != true
        },
        readOutputVolume: { deviceID, element in
          let volume = self.volumes[deviceID]?[element]
          self.onVolumeRead?(deviceID)
          return volume
        },
        setOutputVolume: { volume, deviceID, element in
          self.writes.append((volume, deviceID, element))
          guard self.volumes[deviceID]?[element] != nil,
            self.writeFailures[deviceID]?.contains(element) != true
          else { return kAudioHardwareBadObjectError }
          if self.dropsCallRestorationWrites, element == OutputVolumeDuckerTests.main {
            return noErr
          }
          self.volumes[deviceID]?[element] = self.roundedVolumeForNextWrite.removeValue(forKey: element)
            ?? self.volumeStep.map { (volume / $0).rounded() * $0 } ?? volume
          return kAudioHardwareNoError
        },
        readOutputMute: { self.mutedDeviceIDs.contains($0) },
        setMute: { mute, deviceID in
          self.muteChanges.append(mute)
          if self.dropsCallRestorationWrites || self.dropsCallUnmuteWrites, !mute,
            self.volumes[deviceID]?[OutputVolumeDuckerTests.main] != nil
          { return noErr }
          if mute {
            self.mutedDeviceIDs.insert(deviceID)
          } else {
            self.mutedDeviceIDs.remove(deviceID)
          }
          return kAudioHardwareNoError
        },
        addPropertyListener: { self.addedListeners.append($0) },
        removePropertyListener: {
          self.removedListeners.append($0)
          self.onRemoveListener?()
        },
        isBluetoothOutput: { self.headsetsByMicrophoneUID.values.contains($0) },
        isHeadsetWithMicrophone: { self.headsetsByMicrophoneUID[$1] == $0 },
        isMicrophoneActiveInAnotherProcess: { self.anotherProcessUsesMicrophone },
        observeMicrophoneUsage: { onChange in
          self.onMicrophoneUsageChange = onChange
          return { self.onMicrophoneUsageChange = nil }
        },
        sleep: { duration in
          try Task.checkCancellation()
          await Task.yield()
          try Task.checkCancellation()
          if self.usesRealSleep { try await Task.sleep(for: duration) }
          self.onSleep?(duration)
        }
      )
    }
  }

  private func makeSettings(
    enabled: Bool = true, level: Float = 0.05, headset: HeadsetDucking = .lower
  ) -> VolumeDuckingSettings {
    let settings = VolumeDuckingSettings(defaults: TemporaryDefaultsSuite().open())
    settings.isVolumeDuckingEnabled = enabled
    settings.volumeDuckingLevel = level
    settings.headsetDucking = headset
    return settings
  }

  private func makeDucker(
    _ settings: VolumeDuckingSettings, _ coreAudio: CoreAudioSpy, microphoneUID: String? = nil
  ) -> OutputVolumeDucker {
    makeDucker(settings, coreAudio, voiceInput: makeVoiceInput(microphoneUID: microphoneUID))
  }

  private func makeVoiceInput(microphoneUID: String?) -> VoiceInputSettings {
    let voiceInput = VoiceInputSettings(defaults: TemporaryDefaultsSuite().open())
    voiceInput.audioInputDeviceUID = microphoneUID
    return voiceInput
  }

  private func makeDucker(
    _ settings: VolumeDuckingSettings, _ coreAudio: CoreAudioSpy, voiceInput: VoiceInputSettings
  ) -> OutputVolumeDucker {
    OutputVolumeDucker(
      settings: settings, voiceInput: voiceInput, coreAudio: coreAudio.makeOperations())
  }

  private func waitForVolume(_ ducker: OutputVolumeDucker) async {
    await ducker.finishRestoring()
  }

  private func startCapture(
    _ ducker: OutputVolumeDucker, _ coreAudio: CoreAudioSpy,
    switchingAfter delay: Duration = .milliseconds(340),
    beforeSwitch: @escaping () -> Void = {}
  ) async {
    ducker.openPanel()
    await ducker.captureWillStart()
    coreAudio.switchHeadsetModeLater(after: delay, beforeSwitch: beforeSwitch)
    ducker.captureDidStart()
    await waitForVolume(ducker)
  }

  @Test func disabledDuckDoesNothing() async {
    let coreAudio = CoreAudioSpy()
    coreAudio.volumes[1] = [Self.main: 0.8]
    let ducker = makeDucker(makeSettings(enabled: false), coreAudio)
    ducker.openPanel()
    await waitForVolume(ducker)
    #expect(!ducker.isDucked)
    #expect(coreAudio.writes.isEmpty)
    #expect(coreAudio.addedListeners.isEmpty)
    #expect(coreAudio.removedListeners.isEmpty)
  }

  @Test func restoreWhenNotDuckedDoesNothing() async {
    let coreAudio = CoreAudioSpy()
    coreAudio.volumes[1] = [Self.main: 0.8]
    let ducker = makeDucker(makeSettings(), coreAudio)
    ducker.restore()
    await waitForVolume(ducker)
    #expect(!ducker.isDucked)
    #expect(coreAudio.writes.isEmpty)
    #expect(coreAudio.removedListeners.isEmpty)
  }

  @Test func volumeBelowTheLevelStaysUnchanged() async {
    let coreAudio = CoreAudioSpy()
    coreAudio.volumes[1] = [Self.main: 0.25]
    let ducker = makeDucker(makeSettings(level: 0.5), coreAudio)

    ducker.openPanel()
    await waitForVolume(ducker)
    ducker.restore()
    await waitForVolume(ducker)

    #expect(coreAudio.writes.isEmpty)
  }

  @Test func volumeRaisedByTheUserStaysWhenItWasNotLowered() async {
    let coreAudio = CoreAudioSpy()
    coreAudio.volumes[1] = [Self.main: 0.03]
    let ducker = makeDucker(makeSettings(), coreAudio)

    ducker.openPanel()
    await waitForVolume(ducker)
    coreAudio.volumes[1] = [Self.main: 0.5]
    ducker.restore()
    await waitForVolume(ducker)

    #expect(coreAudio.volumes[1] == [Self.main: 0.5])
  }

  @Test func volumeChangedByTheUserWhileLoweredStays() async {
    let coreAudio = CoreAudioSpy()
    coreAudio.volumes[1] = [1: 0.8, 2: 0.7]
    let ducker = makeDucker(makeSettings(), coreAudio)

    ducker.openPanel()
    await waitForVolume(ducker)
    coreAudio.volumes[1]?[1] = 0.4
    ducker.captureDidStart()
    ducker.captureWillStop()
    ducker.restore()
    await waitForVolume(ducker)

    #expect(coreAudio.volumes[1] == [1: 0.4, 2: 0.7])

    ducker.openPanel()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == [1: 0.05, 2: 0.05])
    ducker.restore()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == [1: 0.4, 2: 0.7])
  }

  @Test func voiceToggleRestoresVolumeAndKeepsChangesMadeByTheUser() async {
    let coreAudio = CoreAudioSpy()
    coreAudio.volumes[1] = [1: 0.8, 2: 0.7]
    let ducker = makeDucker(makeSettings(), coreAudio)
    ducker.openPanel(voiceInputEnabled: false)
    await waitForVolume(ducker)
    #expect(coreAudio.writes.isEmpty)

    ducker.setVoiceInputEnabled(true)
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == [1: 0.05, 2: 0.05])

    await ducker.captureWillStart()
    ducker.captureDidStart()
    ducker.captureWillStop()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == [1: 0.05, 2: 0.05])

    coreAudio.volumes[1]?[1] = 0.4
    ducker.setVoiceInputEnabled(false)
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == [1: 0.4, 2: 0.7])

    ducker.setVoiceInputEnabled(true)
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == [1: 0.05, 2: 0.05])
    ducker.restore()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == [1: 0.4, 2: 0.7])
  }

  @Test func zeroVolumeChosenByTheUserWhileLoweredStays() async {
    let coreAudio = CoreAudioSpy()
    coreAudio.volumes[1] = [Self.main: 0.8]
    let ducker = makeDucker(makeSettings(level: 0.02), coreAudio)

    ducker.openPanel()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == [Self.main: 0.02])
    coreAudio.volumes[1] = [Self.main: 0]
    ducker.restore()
    await waitForVolume(ducker)

    #expect(coreAudio.volumes[1] == [Self.main: 0])
  }

  @Test func volumeRoundedToZeroByTheDeviceIsRestored() async {
    let coreAudio = CoreAudioSpy()
    coreAudio.volumes[1] = [Self.main: 0.8]
    let ducker = makeDucker(makeSettings(level: 0.02), coreAudio)
    coreAudio.onSleep = { duration in
      if duration == .milliseconds(100) { coreAudio.volumes[1] = [Self.main: 0] }
    }

    ducker.openPanel()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == [Self.main: 0])
    ducker.restore()
    await waitForVolume(ducker)

    #expect(coreAudio.volumes[1] == [Self.main: 0.8])
  }

  @Test func volumeRoundedByTheDeviceIsRestored() async {
    let coreAudio = CoreAudioSpy()
    coreAudio.volumes[1] = [Self.main: 0.8]
    let ducker = makeDucker(makeSettings(level: 0.13), coreAudio)
    coreAudio.onSleep = { duration in
      if duration == .milliseconds(100) { coreAudio.volumes[1] = [Self.main: 0.07] }
    }

    ducker.openPanel()
    await waitForVolume(ducker)
    ducker.restore()
    await waitForVolume(ducker)

    #expect(coreAudio.volumes[1] == [Self.main: 0.8])
  }

  @Test func headsetVolumeChangedByTheUserDuringCaptureStays() async {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset()
    let ducker = makeDucker(makeSettings(headset: .lower), coreAudio)
    await startCapture(ducker, coreAudio)
    coreAudio.volumes[1] = [Self.main: 0.3]

    ducker.captureWillStop()
    #expect(coreAudio.volumes[1] == [Self.main: 0.3])
    ducker.captureDidStart()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == [Self.main: 0.3])
    #expect(coreAudio.mutedDeviceIDs.isEmpty)

    ducker.captureWillStop()
    ducker.restore()
    coreAudio.switchHeadsetModeLater()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == Self.playback)
    coreAudio.switchHeadsetMode()
    #expect(coreAudio.volumes[1] == [Self.main: 0.3])
  }

  @Test(arguments: [0.4, 0.9] as [Float])
  func reopeningWhileRestoringUsesTheNewLevel(level: Float) async {
    let coreAudio = CoreAudioSpy()
    coreAudio.volumes[1] = [Self.main: 0.8]
    let settings = makeSettings()
    let ducker = makeDucker(settings, coreAudio)
    ducker.openPanel()
    await waitForVolume(ducker)

    ducker.restore()
    settings.volumeDuckingLevel = level
    ducker.openPanel()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == [Self.main: min(level, 0.8)])

    ducker.restore()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == [Self.main: 0.8])
  }

  @Test func volumeChangesGraduallyInBothDirections() async {
    let coreAudio = CoreAudioSpy()
    coreAudio.volumes[1] = [Self.main: 0.8]
    let ducker = makeDucker(makeSettings(), coreAudio)

    ducker.openPanel()
    await waitForVolume(ducker)
    let lowering = [0.8] + coreAudio.writes.map(\.volume)
    #expect(lowering.last == 0.05)
    #expect(zip(lowering, lowering.dropFirst()).allSatisfy { $0 > $1 && $0 - $1 < 0.1 })

    coreAudio.writes = []
    ducker.restore()
    await waitForVolume(ducker)
    let raising = [0.05] + coreAudio.writes.map(\.volume)
    #expect(raising.last == 0.8)
    #expect(zip(raising, raising.dropFirst()).allSatisfy { $0 < $1 && $1 - $0 < 0.1 })
    #expect(coreAudio.muteChanges.isEmpty)
  }

  @Test func reopeningWhileRestoringKeepsTheOriginalVolume() async {
    let coreAudio = CoreAudioSpy()
    coreAudio.volumes[1] = [Self.main: 0.8]
    let ducker = makeDucker(makeSettings(), coreAudio)
    ducker.openPanel()
    await waitForVolume(ducker)

    var sleeps = 0
    coreAudio.onSleep = { _ in
      sleeps += 1
      if sleeps == 10 { ducker.openPanel() }
    }
    ducker.restore()
    await waitForVolume(ducker)
    await waitForVolume(ducker)
    #expect(ducker.isDucked)
    #expect(coreAudio.volumes[1] == [Self.main: 0.05])

    ducker.restore()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == [Self.main: 0.8])
  }

  @Test func writableMainVolumeTakesPriorityOverChannels() async {
    let coreAudio = CoreAudioSpy()
    coreAudio.volumes[1] = [Self.main: 0.8, 1: 0.7, 2: 0.6]
    let ducker = makeDucker(makeSettings(level: 0.3), coreAudio)

    ducker.openPanel()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == [Self.main: 0.3, 1: 0.7, 2: 0.6])

    ducker.restore()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == [Self.main: 0.8, 1: 0.7, 2: 0.6])
  }

  @Test func channelVolumesAreLoweredAndRestoredIndividually() async {
    let coreAudio = CoreAudioSpy()
    let original: [AudioObjectPropertyElement: Float] = [Self.main: 0.9, 1: 0.8, 2: 0.6, 3: 0.2, 4: 0.7]
    coreAudio.volumes[1] = original
    coreAudio.readOnlyElements[1] = [Self.main, 4]
    let ducker = makeDucker(makeSettings(level: 0.3), coreAudio)

    ducker.openPanel()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == [Self.main: 0.9, 1: 0.3, 2: 0.3, 3: 0.2, 4: 0.7])

    ducker.restore()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == original)
    #expect(Set(coreAudio.writes.map(\.element)) == [1, 2])
  }

  @Test func writeFailuresDoNotPreventRestoringOtherChannels() async {
    let coreAudio = CoreAudioSpy()
    coreAudio.volumes[1] = [1: 0.7, 2: 0.8]
    coreAudio.writeFailures[1] = [1]
    let ducker = makeDucker(makeSettings(level: 0.3), coreAudio)

    ducker.openPanel()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == [1: 0.7, 2: 0.3])

    ducker.restore()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == [1: 0.7, 2: 0.8])
    #expect(!ducker.isDucked)
  }

  @Test(arguments: [nil as AudioDeviceID?, 1])
  func supportedOutputIsDuckedWhenItBecomesAvailable(initialDeviceID: AudioDeviceID?) async {
    let coreAudio = CoreAudioSpy()
    coreAudio.defaultOutputDeviceID = initialDeviceID
    coreAudio.volumes[2] = [1: 0.8]
    let ducker = makeDucker(makeSettings(level: 0.3), coreAudio)

    ducker.openPanel()
    ducker.openPanel()
    await waitForVolume(ducker)
    #expect(coreAudio.addedListeners.count == 1)
    #expect(coreAudio.writes.isEmpty)

    coreAudio.defaultOutputDeviceID = 2
    ducker.handleOutputDeviceChanged()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[2] == [1: 0.3])

    ducker.restore()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[2] == [1: 0.8])
    #expect(coreAudio.removedListeners.count == 1)
    #expect(coreAudio.removedListeners.first === coreAudio.addedListeners.first)
  }

  @Test func outputDeviceChangeRestoresOldDeviceAndDucksNewDevice() async {
    let coreAudio = CoreAudioSpy()
    coreAudio.volumes = [1: [Self.main: 0.8], 2: [1: 0.6]]
    let ducker = makeDucker(makeSettings(level: 0.3), coreAudio)
    ducker.openPanel()
    await waitForVolume(ducker)

    coreAudio.defaultOutputDeviceID = 2
    ducker.handleOutputDeviceChanged()
    await waitForVolume(ducker)
    #expect(ducker.isDucked)
    #expect(coreAudio.volumes == [1: [Self.main: 0.8], 2: [1: 0.3]])

    ducker.restore()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes == [1: [Self.main: 0.8], 2: [1: 0.6]])
  }

  @Test(arguments: [false, true], [false, true])
  func reconnectingRestoresTheOriginalVolume(inCallMode: Bool, closesBeforeReconnect: Bool) async throws {
    let coreAudio = CoreAudioSpy()
    coreAudio.deviceUIDs = [1: "headset", 2: "speaker"]
    coreAudio.volumes = [1: inCallMode ? Self.call : Self.playback, 2: [Self.main: 0.6]]
    let ducker = makeDucker(makeSettings(level: 0.3), coreAudio)
    ducker.openPanel()
    await waitForVolume(ducker)
    let lowered = try #require(coreAudio.volumes[1])
    coreAudio.volumes[1] = nil
    coreAudio.deviceUIDs.removeValue(forKey: 1)
    coreAudio.defaultOutputDeviceID = 2
    ducker.handleOutputDeviceChanged()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[2] == [Self.main: 0.3])

    if closesBeforeReconnect {
      ducker.restore()
      await waitForVolume(ducker)
    }
    coreAudio.volumes[3] = lowered
    coreAudio.deviceUIDs[3] = "headset"
    coreAudio.defaultOutputDeviceID = 3
    coreAudio.notifyDeviceListChanged()
    ducker.handleOutputDeviceChanged()
    await waitForVolume(ducker)
    if !closesBeforeReconnect {
      #expect(coreAudio.volumes[3] == lowered)
      ducker.restore()
      await waitForVolume(ducker)
    }
    #expect(coreAudio.volumes[3] == (inCallMode ? Self.call : Self.playback))
    #expect(coreAudio.volumes[2] == [Self.main: 0.6])
  }

  @Test(arguments: [false, true])
  func reconnectWithOnlyCallMutePendingLowersPlayback(panelWasOpen: Bool) async throws {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset()
    coreAudio.deviceUIDs = [1: "headset", 2: "speaker"]
    coreAudio.volumes[2] = [Self.main: 0.6]
    let ducker = makeDucker(makeSettings(level: 0.3), coreAudio)
    await startCapture(ducker, coreAudio)
    ducker.captureWillStop()
    ducker.restore()
    coreAudio.switchHeadsetModeLater(after: .zero)
    await waitForVolume(ducker)
    try #require(coreAudio.isMutedInOtherMode)
    try #require(coreAudio.volumes[1] == Self.playback)

    coreAudio.deviceUIDs[1] = nil
    coreAudio.volumes[1] = nil
    coreAudio.defaultOutputDeviceID = 2
    ducker.handleOutputDeviceChanged()
    if panelWasOpen {
      ducker.openPanel()
      await waitForVolume(ducker)
      try #require(coreAudio.volumes[2] == [Self.main: 0.3])
    }

    coreAudio.deviceUIDs[3] = "headset"
    coreAudio.volumes[3] = Self.playback
    coreAudio.headsetsByMicrophoneUID = [nil: 3]
    coreAudio.defaultOutputDeviceID = 3
    if panelWasOpen { ducker.handleOutputDeviceChanged() } else { ducker.openPanel() }

    #expect(try await waitForCondition(timeout: .seconds(1)) {
      coreAudio.volumes[3] == [1: 0.3, 2: 0.3]
    })
    ducker.restore()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[3] == Self.playback)
  }

  @Test(arguments: [HeadsetDucking.lower, .mute], [false, true])
  func captureStartingDuringReconnectUsesTheHeadsetSetting(
    headset: HeadsetDucking, reconnectsInCallMode: Bool
  ) async throws {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset()
    if reconnectsInCallMode { coreAudio.switchHeadsetMode() }
    coreAudio.deviceUIDs[1] = "headset"
    let ducker = makeDucker(makeSettings(level: 0.3, headset: headset), coreAudio)
    ducker.openPanel()
    await waitForVolume(ducker)
    let writtenVolumes = try #require(coreAudio.volumes[1])
    let wasMuted = coreAudio.mutedDeviceIDs.contains(1)
    coreAudio.deviceUIDs[1] = nil
    coreAudio.volumes[1] = nil
    coreAudio.mutedDeviceIDs.remove(1)
    coreAudio.defaultOutputDeviceID = nil
    ducker.handleOutputDeviceChanged()

    coreAudio.usesRealSleep = true
    coreAudio.deviceUIDs[3] = "headset"
    coreAudio.headsetsByMicrophoneUID = [nil: 3]
    coreAudio.defaultOutputDeviceID = 3
    coreAudio.volumes[3] = writtenVolumes
    if wasMuted { coreAudio.mutedDeviceIDs.insert(3) }
    ducker.handleOutputDeviceChanged()
    await ducker.captureWillStart()
    ducker.captureDidStart()

    try #require(await waitForCondition(timeout: .seconds(2)) {
      coreAudio.removedListeners.contains { $0.objectID == 3 }
    })
    try #require(await waitForCondition(timeout: .milliseconds(300)) {
      coreAudio.volumes[3] == writtenVolumes && coreAudio.mutedDeviceIDs.contains(3) == wasMuted
    })

    if !reconnectsInCallMode {
      coreAudio.volumes[3] = Self.call
      coreAudio.mutedDeviceIDs.remove(3)
      let callVolume: Float = headset == .mute ? 0.5 : 0.3
      try #require(await waitForCondition(timeout: .seconds(1)) {
        coreAudio.volumes[3] == [Self.main: callVolume]
          && coreAudio.mutedDeviceIDs.contains(3) == wasMuted
      })
    }
    ducker.captureWillStop()
    if !reconnectsInCallMode {
      #expect(coreAudio.volumes[3] == Self.call)
      coreAudio.volumes[3] = writtenVolumes
      if wasMuted { coreAudio.mutedDeviceIDs.insert(3) } else { coreAudio.mutedDeviceIDs.remove(3) }
    }
    coreAudio.usesRealSleep = false
    ducker.restore()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[3] == (reconnectsInCallMode ? Self.call : Self.playback))
    #expect(!coreAudio.mutedDeviceIDs.contains(3))
  }

  @Test func headsetReconnectWaitsForSavedVolumeAfterTheFirst300Milliseconds() async throws {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset()
    coreAudio.deviceUIDs[1] = "headset"
    let ducker = makeDucker(makeSettings(level: 0.3), coreAudio)
    ducker.openPanel()
    await waitForVolume(ducker)
    let lowered = try #require(coreAudio.volumes[1])
    coreAudio.deviceUIDs[1] = nil
    coreAudio.volumes[1] = nil
    coreAudio.defaultOutputDeviceID = nil
    ducker.handleOutputDeviceChanged()
    ducker.restore()

    coreAudio.usesRealSleep = true
    coreAudio.deviceUIDs[3] = "headset"
    coreAudio.headsetsByMicrophoneUID = [nil: 3]
    coreAudio.defaultOutputDeviceID = 3
    coreAudio.volumes[3] = [1: 0.5, 2: 0.5]
    ducker.handleOutputDeviceChanged()
    try await Task.sleep(for: .milliseconds(350))
    coreAudio.volumes[3] = lowered

    #expect(try await waitForCondition(timeout: .seconds(1)) {
      coreAudio.volumes[3] == Self.playback
    })
  }

  @Test(arguments: [false, true], [false, true])
  func headsetReconnectWaitsForSavedVolume(
    inCallMode: Bool, userChangedVolume: Bool
  ) async throws {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset()
    if inCallMode { coreAudio.switchHeadsetMode() }
    coreAudio.deviceUIDs[1] = "headset"
    let ducker = makeDucker(makeSettings(level: 0.3), coreAudio)
    ducker.openPanel()
    await waitForVolume(ducker)
    let lowered = try #require(coreAudio.volumes[1])
    coreAudio.deviceUIDs[1] = nil
    coreAudio.volumes[1] = nil
    coreAudio.defaultOutputDeviceID = nil
    ducker.handleOutputDeviceChanged()
    ducker.restore()

    let original = inCallMode ? Self.call : Self.playback
    let chosen: [AudioObjectPropertyElement: Float] = inCallMode
      ? [Self.main: 0.43] : [1: 0.42, 2: 0.52]
    coreAudio.deviceUIDs[3] = "headset"
    coreAudio.headsetsByMicrophoneUID = [nil: 3]
    coreAudio.defaultOutputDeviceID = 3
    coreAudio.volumes[3] = inCallMode ? [Self.main: 0.7] : [1: 0.3, 2: 0.8]
    let beforeReconnect = coreAudio.writes.count
    ducker.handleOutputDeviceChanged()
    #expect(coreAudio.writes.count == beforeReconnect)

    let saved = userChangedVolume ? chosen : lowered
    coreAudio.volumes[3] = saved
    coreAudio.notifyDeviceListChanged()
    if userChangedVolume {
      try #require(await waitForCondition(timeout: .seconds(2)) {
        coreAudio.removedListeners.contains { $0.objectID == 3 }
      })
      #expect(coreAudio.writes.count == beforeReconnect)
      #expect(coreAudio.volumes[3] == chosen)
    } else {
      try #require(await waitForCondition(timeout: .seconds(2)) {
        coreAudio.volumes[3] == original
      })
    }
  }

  enum RightChannelOnReconnect: CaseIterable {
    case previousFadeStep
    case changedWhileDisconnected
    case changedAfterSettling
  }

  @Test(arguments: RightChannelOnReconnect.allCases)
  func headsetReconnectRestoresBothChannelsAfterTheCallSwitch(
    rightChannel: RightChannelOnReconnect
  ) async throws {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset()
    coreAudio.volumes[1] = [1: 0.63, 2: 0.63]
    coreAudio.deviceUIDs[1] = "headset"
    let ducker = makeDucker(makeSettings(level: 0.3), coreAudio)
    ducker.openPanel()
    await ducker.captureWillStart()
    coreAudio.switchHeadsetModeLater(after: .milliseconds(135))
    ducker.captureDidStart()
    await waitForVolume(ducker)
    let rightStep = try #require(coreAudio.writes.last { $0.element == 2 && $0.volume > 0.3 })
    try #require(abs(rightStep.volume - 0.355) < 0.001)
    try #require(coreAudio.writes.last { $0.element == 2 }?.volume == 0.3)
    coreAudio.deviceUIDs[1] = nil
    coreAudio.volumes[1] = nil
    coreAudio.defaultOutputDeviceID = nil
    ducker.handleOutputDeviceChanged()
    ducker.restore()

    coreAudio.deviceUIDs[3] = "headset"
    coreAudio.headsetsByMicrophoneUID = [nil: 3]
    coreAudio.defaultOutputDeviceID = 3
    let changedWhileDisconnected = rightChannel == .changedWhileDisconnected
    coreAudio.volumes[3] = [1: 0.3, 2: changedWhileDisconnected ? 0.49 : 0.355]
    if !changedWhileDisconnected { coreAudio.writeFailures[3] = [2] }
    ducker.handleOutputDeviceChanged()
    try #require(await waitForCondition(timeout: .seconds(2)) {
      coreAudio.volumes[3]?[1] == 0.63
    })
    if rightChannel == .changedAfterSettling {
      coreAudio.volumes[3]?[2] = 0.49
    }
    coreAudio.writeFailures[3] = nil
    ducker.handleOutputDeviceChanged()
    let expectedRight: Float = rightChannel == .previousFadeStep ? 0.63 : 0.49
    #expect(coreAudio.volumes[3] == [1: 0.63, 2: expectedRight])
  }

  @Test(arguments: [false, true])
  func failedRestoreFadeKeepsOriginalVolumeOnlyForDisconnect(disconnects: Bool) async throws {
    let coreAudio = CoreAudioSpy()
    coreAudio.deviceUIDs[1] = "output"
    coreAudio.volumes[1] = Self.playback
    let ducker = makeDucker(makeSettings(level: 0.3), coreAudio)
    ducker.openPanel()
    await waitForVolume(ducker)
    try #require(coreAudio.volumes[1] == [1: 0.3, 2: 0.3])

    var elapsed = Duration.zero
    coreAudio.onSleep = { duration in
      elapsed += duration
      if elapsed >= .milliseconds(100) {
        coreAudio.writeFailures[1] = [1]
        coreAudio.onSleep = nil
      }
    }
    ducker.restore()
    await waitForVolume(ducker)
    let interrupted = try #require(coreAudio.volumes[1]?[1])
    try #require(interrupted > 0.3 && interrupted < 0.75)
    #expect(coreAudio.volumes[1]?[2] == 0.7)

    if disconnects {
      coreAudio.deviceUIDs[1] = nil
      coreAudio.volumes[1] = nil
      coreAudio.defaultOutputDeviceID = nil
      ducker.handleOutputDeviceChanged()
      coreAudio.deviceUIDs[3] = "output"
      coreAudio.volumes[3] = [1: interrupted, 2: 0.7]
      ducker.handleOutputDeviceChanged()
      #expect(coreAudio.volumes[3] == Self.playback)
    } else {
      let writesAfterRestore = coreAudio.writes.count
      ducker.handleOutputDeviceChanged()
      await waitForVolume(ducker)
      #expect(coreAudio.writes.count == writesAfterRestore)
      coreAudio.volumes[1]?[1] = 0.6
      coreAudio.writeFailures[1] = nil
      ducker.openPanel()
      await waitForVolume(ducker)
      #expect(coreAudio.volumes[1] == [1: 0.3, 2: 0.3])
      ducker.restore()
      await waitForVolume(ducker)
      #expect(coreAudio.volumes[1] == [1: 0.6, 2: 0.7])
    }
  }

  @Test(arguments: [false, true])
  func reconnectUsesRoundingToleranceOnlyWithoutReadback(readBackBeforeDisconnect: Bool) async throws {
    let coreAudio = CoreAudioSpy()
    coreAudio.deviceUIDs[1] = "output"
    coreAudio.volumes[1] = [Self.main: 0.75]
    let ducker = makeDucker(makeSettings(level: 9.0 / 32), coreAudio)
    let rounded: Float = 5.0 / 16
    let changedWhileDisconnected: Float = 0.3
    coreAudio.volumeStep = 1.0 / 16
    var volumeBeforeDisconnect: Float?
    coreAudio.onSleep = { duration in
      if duration == .milliseconds(100) {
        coreAudio.onSleep = nil
        volumeBeforeDisconnect = coreAudio.volumes[1]?[Self.main]
        if !readBackBeforeDisconnect {
          coreAudio.deviceUIDs[1] = nil
          coreAudio.volumes[1] = nil
          coreAudio.defaultOutputDeviceID = nil
          ducker.handleOutputDeviceChanged()
        }
      }
    }
    ducker.openPanel()
    await waitForVolume(ducker)
    try #require(volumeBeforeDisconnect == rounded)
    if readBackBeforeDisconnect {
      coreAudio.deviceUIDs[1] = nil
      coreAudio.volumes[1] = nil
      coreAudio.defaultOutputDeviceID = nil
      ducker.handleOutputDeviceChanged()
    }
    ducker.restore()

    coreAudio.deviceUIDs[3] = "output"
    coreAudio.volumes[3] = [Self.main: readBackBeforeDisconnect ? changedWhileDisconnected : rounded]
    ducker.handleOutputDeviceChanged()
    #expect(coreAudio.volumes[3] == [
      Self.main: readBackBeforeDisconnect ? changedWhileDisconnected : 0.75
    ])
  }

  @Test(arguments: [1, 2], [false, true])
  func temporarilyUnreadableReconnectedOutputKeepsOriginalVolume(
    readableSamples: Int, closesWhileUnreadable: Bool
  ) async throws {
    let coreAudio = CoreAudioSpy()
    coreAudio.deviceUIDs[1] = "output"
    coreAudio.volumes[1] = [Self.main: 0.75]
    let ducker = makeDucker(makeSettings(level: 0.3), coreAudio)
    ducker.openPanel()
    await waitForVolume(ducker)
    let lowered = try #require(coreAudio.volumes[1])

    coreAudio.deviceUIDs[1] = nil
    coreAudio.volumes[1] = nil
    coreAudio.defaultOutputDeviceID = nil
    ducker.handleOutputDeviceChanged()

    coreAudio.deviceUIDs[3] = "output"
    coreAudio.volumes[3] = lowered
    coreAudio.defaultOutputDeviceID = 3
    var samples = 0
    coreAudio.onVolumeRead = { deviceID in
      guard deviceID == 3 else { return }
      samples += 1
      if samples == readableSamples {
        coreAudio.volumes[3] = nil
        coreAudio.onVolumeRead = nil
      }
    }
    ducker.handleOutputDeviceChanged()
    try #require(coreAudio.volumes[3] == nil)
    if closesWhileUnreadable {
      ducker.restore()
      await waitForVolume(ducker)
    }

    coreAudio.volumes[3] = lowered
    ducker.handleOutputDeviceChanged()
    if !closesWhileUnreadable {
      await waitForVolume(ducker)
      #expect(coreAudio.volumes[3] == lowered)
      ducker.restore()
    }
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[3] == [Self.main: 0.75])
  }

  @Test(arguments: [false, true])
  func reconnectWaitsForVolumeAndPreservesDisconnectedChanges(inCallMode: Bool) async throws {
    let coreAudio = CoreAudioSpy()
    coreAudio.deviceUIDs = [1: "headset"]
    coreAudio.volumes[1] = inCallMode ? Self.call : Self.playback
    let ducker = makeDucker(makeSettings(level: 0.3), coreAudio)
    ducker.openPanel()
    await waitForVolume(ducker)

    var changed = try #require(coreAudio.volumes[1])
    changed[inCallMode ? Self.main : 1] = 0.2
    coreAudio.volumes[1] = nil
    coreAudio.deviceUIDs[1] = nil
    coreAudio.defaultOutputDeviceID = nil
    ducker.handleOutputDeviceChanged()
    ducker.restore()
    let writesWhileDisconnected = coreAudio.writes.count

    coreAudio.deviceUIDs[3] = "headset"
    coreAudio.defaultOutputDeviceID = 3
    ducker.handleOutputDeviceChanged()
    #expect(coreAudio.writes.count == writesWhileDisconnected)
    coreAudio.onSleep = { duration in
      guard duration == .milliseconds(100) else { return }
      coreAudio.onSleep = nil
      coreAudio.volumes[3] = changed
      coreAudio.writeFailures[3] = [2]
    }
    try #require(await waitForCondition(timeout: .seconds(2)) { coreAudio.volumes[3] == changed })
    coreAudio.writeFailures[3] = nil
    if inCallMode {
      #expect(coreAudio.writes.count == writesWhileDisconnected)
    } else {
      try #require(
        await waitForCondition(timeout: .seconds(2)) { coreAudio.volumes[3] == [1: 0.2, 2: 0.7] })
    }
    #expect(coreAudio.writes.dropFirst(writesWhileDisconnected).allSatisfy {
      $0.deviceID == 3 && $0.element == 2
    })
  }

  enum ReconnectedVolumeUnavailable: CaseIterable {
    case unreadable
    case unwritable
    case differentMode
  }

  @Test(arguments: ReconnectedVolumeUnavailable.allCases)
  func reconnectPollingBacksOffAndRestoresWithoutNotification(
    unavailable: ReconnectedVolumeUnavailable
  ) async throws {
    let coreAudio = CoreAudioSpy()
    coreAudio.deviceUIDs[1] = "output"
    coreAudio.volumes[1] = [Self.main: 0.75]
    let ducker = makeDucker(makeSettings(level: 0.3), coreAudio)
    ducker.openPanel()
    await waitForVolume(ducker)
    let lowered = try #require(coreAudio.volumes[1])
    coreAudio.volumes[1] = nil
    coreAudio.deviceUIDs[1] = nil
    coreAudio.defaultOutputDeviceID = nil
    ducker.handleOutputDeviceChanged()
    ducker.restore()

    coreAudio.deviceUIDs[3] = "output"
    switch unavailable {
    case .unreadable:
      break
    case .unwritable:
      coreAudio.volumes[3] = lowered
      coreAudio.writeFailures[3] = [Self.main]
    case .differentMode:
      coreAudio.volumes[3] = Self.playback
    }
    var retryIntervals: [Duration] = []
    coreAudio.onSleep = { interval in
      retryIntervals.append(interval)
      if retryIntervals.count == 9 {
        coreAudio.volumes[3] = lowered
        coreAudio.writeFailures[3] = nil
      }
    }
    ducker.handleOutputDeviceChanged()
    try #require(await waitForCondition(timeout: .seconds(2)) {
      coreAudio.volumes[3] == [Self.main: 0.75]
    })
    #expect(Array(retryIntervals.prefix(2)) == [.milliseconds(100), .milliseconds(100)])
    #expect(retryIntervals.dropFirst(2).allSatisfy { $0 > .milliseconds(100) })
    #expect(retryIntervals.suffix(3).allSatisfy { $0 == .seconds(2) })
    #expect(retryIntervals.count == 9)
  }

  enum ReconnectedMuteMode: CaseIterable {
    case playback
    case call
    case callRejectsUnmute
  }

  @Test(arguments: ReconnectedMuteMode.allCases)
  func reconnectClearsMuteLeftByKoecho(mode: ReconnectedMuteMode) async throws {
    let inCallMode = mode != .playback
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset()
    if inCallMode { coreAudio.switchHeadsetMode() }
    coreAudio.deviceUIDs[1] = "headset"
    let ducker = makeDucker(makeSettings(headset: .mute), coreAudio)
    ducker.openPanel()
    await waitForVolume(ducker)
    try #require(coreAudio.mutedDeviceIDs.contains(1))
    let lowered = try #require(coreAudio.volumes[1])

    coreAudio.deviceUIDs[1] = nil
    coreAudio.volumes[1] = nil
    coreAudio.defaultOutputDeviceID = nil
    ducker.handleOutputDeviceChanged()
    ducker.restore()
    coreAudio.deviceUIDs[3] = "headset"
    coreAudio.headsetsByMicrophoneUID = [nil: 3]
    coreAudio.dropsCallUnmuteWrites = mode == .callRejectsUnmute
    let muteWritesBeforeReconnect = coreAudio.muteChanges.count
    coreAudio.mutedDeviceIDs = [3]
    coreAudio.volumes[3] = lowered
    coreAudio.notifyDeviceListChanged()

    if mode == .callRejectsUnmute {
      try #require(await waitForCondition(timeout: .seconds(2)) {
        coreAudio.volumes[3] == Self.call && coreAudio.muteChanges.count >= muteWritesBeforeReconnect + 4
      })
      let retriedAfterLimit = try await waitForCondition(timeout: .milliseconds(100)) {
        coreAudio.muteChanges.count > muteWritesBeforeReconnect + 4
      }
      #expect(!retriedAfterLimit)
      #expect(coreAudio.mutedDeviceIDs.contains(3))
      return
    }
    try #require(
      await waitForCondition(timeout: .seconds(2)) { !coreAudio.mutedDeviceIDs.contains(3) })
    #expect(coreAudio.volumes[3] == (inCallMode ? Self.call : Self.playback))
  }

  @Test func returningToCallModeAfterReconnectKeepsTheRecordingMuted() async throws {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset()
    coreAudio.deviceUIDs[1] = "headset"
    let ducker = makeDucker(makeSettings(headset: .mute), coreAudio)
    await startCapture(ducker, coreAudio)
    try #require(coreAudio.mutedDeviceIDs.contains(1))
    coreAudio.switchHeadsetMode()
    let loweredPlayback = try #require(coreAudio.volumes[1])
    coreAudio.deviceUIDs[1] = nil
    coreAudio.volumes[1] = nil
    coreAudio.defaultOutputDeviceID = nil
    ducker.handleOutputDeviceChanged()
    ducker.restore()

    coreAudio.headsetsByMicrophoneUID = [nil: 3]
    coreAudio.deviceUIDs[3] = "headset"
    coreAudio.defaultOutputDeviceID = 3
    coreAudio.volumes[3] = loweredPlayback
    coreAudio.mutedDeviceIDs = [3]
    ducker.handleOutputDeviceChanged()
    try #require(await waitForCondition(timeout: .seconds(2)) {
      coreAudio.volumes[3] == Self.playback && coreAudio.mutedDeviceIDs.isEmpty
    })
    ducker.openPanel()
    await waitForVolume(ducker)
    await ducker.captureWillStart()
    coreAudio.volumes[3] = Self.call
    coreAudio.mutedDeviceIDs = [3]
    ducker.captureDidStart()
    await waitForVolume(ducker)
    #expect(coreAudio.mutedDeviceIDs.contains(3))
    ducker.captureWillStop()
    coreAudio.volumes[3] = Self.playback
    coreAudio.mutedDeviceIDs = [3]
    ducker.restore()
    await waitForVolume(ducker)
  }

  @Test(arguments: [false, true])
  func callVolumeChosenByUserSurvivesCaptureRebuildAndReconnect(
    switchesToPlaybackDuringRebuild: Bool
  ) async throws {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset()
    coreAudio.deviceUIDs[1] = "headset"
    let ducker = makeDucker(makeSettings(level: 0.3), coreAudio)
    await startCapture(ducker, coreAudio)
    try #require(coreAudio.volumes[1] == [Self.main: 0.3])

    let chosen: [AudioObjectPropertyElement: Float] = [Self.main: 0.4]
    coreAudio.volumes[1] = chosen
    if switchesToPlaybackDuringRebuild { coreAudio.switchHeadsetMode() }
    await ducker.captureWillStart()
    if switchesToPlaybackDuringRebuild {
      coreAudio.switchHeadsetModeLater(after: .milliseconds(340))
    }
    ducker.captureDidStart()
    await waitForVolume(ducker)
    try #require(coreAudio.volumes[1] == chosen)
    coreAudio.switchHeadsetMode()
    let loweredPlayback = try #require(coreAudio.volumes[1])

    coreAudio.deviceUIDs[1] = nil
    coreAudio.volumes[1] = nil
    coreAudio.defaultOutputDeviceID = nil
    ducker.handleOutputDeviceChanged()
    ducker.restore()

    coreAudio.deviceUIDs[3] = "headset"
    coreAudio.volumes[3] = loweredPlayback
    ducker.handleOutputDeviceChanged()
    try #require(coreAudio.volumes[3] == Self.playback)
    let listener = try #require(coreAudio.addedListeners.last { $0.objectID == 3 })
    coreAudio.volumes[3] = chosen
    withUnsafePointer(to: listener.address) { listener.block(1, $0) }
    try #require(
      await waitForCondition(timeout: .seconds(2)) {
        coreAudio.removedListeners.contains { $0 === listener }
      })
    #expect(coreAudio.volumes[3] == chosen)
  }

  @Test(arguments: [HeadsetDucking.lower, .mute])
  func userUnmuteDoesNotReapplyDuckingWithPendingCallRestoration(headset: HeadsetDucking) async throws {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset()
    coreAudio.deviceUIDs[1] = "headset"
    let ducker = makeDucker(makeSettings(level: 0.3, headset: headset), coreAudio)
    await startCapture(ducker, coreAudio)
    coreAudio.switchHeadsetMode()
    let loweredPlayback = try #require(coreAudio.volumes[1])
    let mutedInPlayback = coreAudio.mutedDeviceIDs.contains(1)
    coreAudio.deviceUIDs[1] = nil
    coreAudio.volumes[1] = nil
    coreAudio.defaultOutputDeviceID = nil
    ducker.handleOutputDeviceChanged()
    ducker.restore()

    coreAudio.deviceUIDs[3] = "headset"
    coreAudio.volumes[3] = loweredPlayback
    coreAudio.mutedDeviceIDs = mutedInPlayback ? [3] : []
    coreAudio.headsetsByMicrophoneUID = [nil: 3]
    coreAudio.defaultOutputDeviceID = 3
    ducker.handleOutputDeviceChanged()
    try #require(await waitForCondition(timeout: .seconds(2)) {
      coreAudio.volumes[3] == Self.playback
    })
    try #require(coreAudio.mutedDeviceIDs.isEmpty)

    coreAudio.mutedDeviceIDs.insert(3)
    ducker.openPanel()
    await waitForVolume(ducker)
    let listener = try #require(coreAudio.addedListeners.last { $0.objectID == 3 })
    coreAudio.mutedDeviceIDs.remove(3)
    var observedUnmute = false
    coreAudio.onVolumeRead = { deviceID in
      if deviceID == 3 { observedUnmute = true }
    }
    withUnsafePointer(to: listener.address) { listener.block(1, $0) }
    try #require(await waitForCondition(timeout: .seconds(2)) { observedUnmute })
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[3] == Self.playback)
    #expect(coreAudio.mutedDeviceIDs.isEmpty)
    ducker.restore()
  }

  @Test(arguments: [HeadsetDucking.lower, .mute])
  func reconnectRestoresPlaybackAndThenCallMode(headset: HeadsetDucking) async throws {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset()
    coreAudio.deviceUIDs[1] = "headset"
    let ducker = makeDucker(makeSettings(level: 0.3, headset: headset), coreAudio)
    await startCapture(ducker, coreAudio)
    let loweredCall = try #require(coreAudio.volumes[1])
    let mutedInCall = coreAudio.mutedDeviceIDs.contains(1)
    coreAudio.switchHeadsetMode()
    let loweredPlayback = try #require(coreAudio.volumes[1])
    let mutedInPlayback = coreAudio.mutedDeviceIDs.contains(1)
    coreAudio.deviceUIDs[1] = nil
    coreAudio.volumes[1] = nil
    coreAudio.defaultOutputDeviceID = nil
    ducker.handleOutputDeviceChanged()
    ducker.restore()

    coreAudio.deviceUIDs[3] = "headset"
    coreAudio.volumes[3] = loweredPlayback
    coreAudio.mutedDeviceIDs = mutedInPlayback ? [3] : []
    coreAudio.notifyDeviceListChanged()
    try #require(await waitForCondition(timeout: .seconds(2)) { coreAudio.volumes[3] == Self.playback })
    #expect(coreAudio.mutedDeviceIDs.isEmpty)

    let listener = try #require(coreAudio.addedListeners.last { $0.objectID == 3 })
    coreAudio.volumes[3] = loweredCall
    coreAudio.mutedDeviceIDs = mutedInCall ? [3] : []
    withUnsafePointer(to: listener.address) { listener.block(1, $0) }
    try #require(await waitForCondition(timeout: .seconds(2)) {
      coreAudio.volumes[3] == Self.call && coreAudio.mutedDeviceIDs.isEmpty
    })
  }

  @Test func listenerIsInstalledOnceAcrossDeviceChangesAndRemovedOnRestore() throws {
    let coreAudio = CoreAudioSpy()
    coreAudio.volumes = [1: [Self.main: 0.8], 2: [Self.main: 0.6]]
    let ducker = makeDucker(makeSettings(level: 0.3), coreAudio)

    ducker.openPanel()
    let listener = try #require(coreAudio.addedListeners.first)

    coreAudio.defaultOutputDeviceID = 2
    ducker.handleOutputDeviceChanged()

    #expect(coreAudio.addedListeners.count == 1)
    #expect(listener.objectID == AudioObjectID(kAudioObjectSystemObject))
    #expect(listener.address.mSelector == kAudioHardwarePropertyDefaultOutputDevice)
    #expect(listener.address.mScope == kAudioObjectPropertyScopeGlobal)
    #expect(listener.address.mElement == kAudioObjectPropertyElementMain)
    #expect(listener.queue === DispatchQueue.main)

    ducker.restore()

    #expect(coreAudio.removedListeners.count == 1)
    #expect(coreAudio.removedListeners.first === listener)
  }

  @Test func repeatedDuckAndRestorePairsEachListenerRegistration() {
    let coreAudio = CoreAudioSpy()
    coreAudio.volumes[1] = [Self.main: 0.8]
    let ducker = makeDucker(makeSettings(level: 0.3), coreAudio)

    ducker.openPanel()
    ducker.restore()
    ducker.openPanel()
    ducker.restore()

    #expect(coreAudio.addedListeners.count == 2)
    #expect(coreAudio.removedListeners.count == 2)
    #expect(coreAudio.addedListeners[0] === coreAudio.removedListeners[0])
    #expect(coreAudio.addedListeners[1] === coreAudio.removedListeners[1])
  }

  @Test func deinitRestoresVolumeAndRemovesListenerThroughInjectedCoreAudio() async {
    let coreAudio = CoreAudioSpy()
    coreAudio.volumes[1] = [1: 0.8, 2: 0.6]
    weak var weakDucker: OutputVolumeDucker?

    do {
      let ducker = makeDucker(makeSettings(level: 0.3), coreAudio)
      weakDucker = ducker
      ducker.openPanel()
      await waitForVolume(ducker)
      #expect(coreAudio.volumes[1] == [1: 0.3, 2: 0.3])
    }

    #expect(weakDucker == nil)
    #expect(coreAudio.volumes[1] == [1: 0.8, 2: 0.6])
    #expect(coreAudio.removedListeners.count == 1)
    #expect(coreAudio.addedListeners.first === coreAudio.removedListeners.first)
  }

  @Test func offActorReleaseRestoresVolumeAndRemovesTheRegisteredListener() async throws {
    let coreAudio = CoreAudioSpy()
    coreAudio.volumes[1] = [Self.main: 0.8]
    var ducker: OutputVolumeDucker? = makeDucker(makeSettings(level: 0.3), coreAudio)
    ducker?.openPanel()
    await ducker?.finishRestoring()
    #expect(coreAudio.volumes[1] == [Self.main: 0.3])
    let owner = Mutex(ducker)
    ducker = nil

    await withCheckedContinuation { continuation in
      coreAudio.onRemoveListener = { continuation.resume() }
      Task.detached {
        owner.withLock { $0 = nil }
      }
    }

    #expect(coreAudio.volumes[1] == [Self.main: 0.8])
    #expect(coreAudio.addedListeners.first === coreAudio.removedListeners.first)
  }

  @Test(arguments: [nil as String?, "headset-microphone"])
  func mutedHeadsetIsSilentFromBeforeTheSwitchUntilTheSoundReturns(microphoneUID: String?) async {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset(microphoneUID: microphoneUID)
    let ducker = makeDucker(
      makeSettings(headset: .mute), coreAudio, microphoneUID: microphoneUID)

    for _ in 0..<2 {
      await startCapture(ducker, coreAudio) {
        #expect(coreAudio.volumes[1] == [1: 0, 2: 0])
        #expect(coreAudio.mutedDeviceIDs == [1])
      }
      #expect(coreAudio.mutedDeviceIDs == [1])

      ducker.captureWillStop()
      ducker.restore()
      coreAudio.onSleep = { _ in
        coreAudio.switchHeadsetMode()
        coreAudio.onSleep = { _ in
          #expect(coreAudio.mutedDeviceIDs == [1] || coreAudio.volumes[1] != Self.playback)
        }
      }
      await waitForVolume(ducker)
      #expect(coreAudio.volumes[1] == Self.playback)
      #expect(coreAudio.mutedDeviceIDs.isEmpty)
      coreAudio.onSleep = nil
    }
    coreAudio.switchHeadsetMode()
    #expect(coreAudio.volumes[1] == Self.call)
  }

  @Test func loweredHeadsetStaysAudibleAtTheLevelDuringCapture() async {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset()
    let ducker = makeDucker(makeSettings(headset: .lower), coreAudio)

    for _ in 0..<2 {
      await startCapture(ducker, coreAudio) {
        #expect(coreAudio.volumes[1] == [1: 0.05, 2: 0.05])
        #expect(coreAudio.mutedDeviceIDs.isEmpty)
      }
      ducker.captureDidStart()
      #expect(coreAudio.volumes[1] == [Self.main: 0.07])
      #expect(coreAudio.mutedDeviceIDs.isEmpty)

      ducker.captureWillStop()
      ducker.restore()
      #expect(coreAudio.volumes[1] == Self.call)
      #expect(coreAudio.mutedDeviceIDs == [1])

      coreAudio.onSleep = { _ in
        coreAudio.switchHeadsetMode()
        coreAudio.onSleep = nil
      }
      await waitForVolume(ducker)
      #expect(coreAudio.volumes[1] == Self.playback)
      #expect(coreAudio.mutedDeviceIDs.isEmpty)
    }
  }

  @Test(arguments: [(0, 0), (0.02, 0.07), (0.3, 0.3)] as [(Float, Float)])
  func loweredHeadsetIsSilentDuringCaptureOnlyAtZero(level: Float, callVolume: Float) async {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset()
    let ducker = makeDucker(makeSettings(level: level, headset: .lower), coreAudio)

    await startCapture(ducker, coreAudio) {
      #expect(coreAudio.volumes[1] == [1: level, 2: level])
    }

    #expect(coreAudio.volumes[1] == [Self.main: callVolume])
  }

  @Test func headsetMicrophoneOpensWithoutWaitingForTheVolume() async {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset()
    let ducker = makeDucker(makeSettings(), coreAudio)
    var sleeps = 0
    coreAudio.onSleep = { _ in sleeps += 1 }

    ducker.openPanel()
    await ducker.captureWillStart()

    #expect(sleeps == 0)
  }

  @Test(arguments: [HeadsetDucking.mute, .lower], [20, 60, 100, 120])
  func headsetSwitchingWhileItsVolumeFallsRestoresBothVolumes(
    headset: HeadsetDucking, milliseconds: Int
  ) async {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset()
    let ducker = makeDucker(makeSettings(headset: headset), coreAudio)

    await startCapture(ducker, coreAudio, switchingAfter: .milliseconds(milliseconds))
    #expect(coreAudio.volumes[1] == (headset == .mute ? Self.call : [Self.main: 0.07]))
    #expect(coreAudio.mutedDeviceIDs == (headset == .mute ? [1] : []))

    ducker.captureWillStop()
    ducker.restore()
    #expect(coreAudio.volumes[1] == Self.call)
    coreAudio.switchHeadsetMode()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == Self.playback)
    #expect(coreAudio.mutedDeviceIDs.isEmpty)
  }

  @Test func headsetIsLoweredWhenItSwitchesAfterCaptureStarts() async {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset()
    let ducker = makeDucker(makeSettings(headset: .lower), coreAudio)
    ducker.openPanel()
    await ducker.captureWillStart()
    ducker.captureDidStart()

    coreAudio.onSleep = { _ in
      coreAudio.switchHeadsetMode()
      coreAudio.onSleep = nil
    }
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == [Self.main: 0.07])

    ducker.captureWillStop()
    ducker.restore()
    #expect(coreAudio.volumes[1] == Self.call)
    coreAudio.switchHeadsetMode()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == Self.playback)
  }

  @Test func unmuteBeforeHeadsetSwitchWithVolumeNearOpeningVolume() async {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset()
    let ducker = makeDucker(makeSettings(headset: .mute), coreAudio)
    ducker.openPanel()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == [1: 0, 2: 0])
    #expect(coreAudio.mutedDeviceIDs == [1])
    coreAudio.mutedDeviceIDs.remove(1)
    coreAudio.volumes[1]?[1] = 0.77

    ducker.captureDidStart()
    coreAudio.switchHeadsetModeLater()
    await waitForVolume(ducker)
    ducker.captureWillStop()
    ducker.restore()
    coreAudio.switchHeadsetMode()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1]?[1] == 0.77)
  }

  @Test(arguments: [false, true])
  func unmutingWhileCaptureWaitsForCallModeKeepsBothModesAudible(
    wasAlreadyMuted: Bool
  ) async throws {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset()
    let ducker = makeDucker(makeSettings(headset: .mute), coreAudio)
    ducker.openPanel()
    if wasAlreadyMuted { await waitForVolume(ducker) }
    await ducker.captureWillStart()

    var elapsed = Duration.zero
    coreAudio.onSleep = { duration in
      elapsed += duration
      if elapsed == .milliseconds(200) {
        #expect(coreAudio.mutedDeviceIDs == [1])
        coreAudio.unmuteHeadset()
        coreAudio.muteChanges.removeAll()
      }
      if elapsed == .milliseconds(400) {
        coreAudio.onSleep = nil
        #expect(coreAudio.volumes[1] == Self.playback)
        coreAudio.switchHeadsetMode()
      }
    }
    ducker.captureDidStart()
    await waitForVolume(ducker)

    try #require(elapsed == .milliseconds(400))
    #expect(coreAudio.volumes[1] == Self.call)
    #expect(coreAudio.mutedDeviceIDs.isEmpty)
    #expect(!coreAudio.muteChanges.contains(true))
  }

  @Test func headsetUnmutedByTheUserDuringCaptureStaysAudibleUntilThePanelReopens() async {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset()
    let ducker = makeDucker(makeSettings(headset: .mute), coreAudio)
    await startCapture(ducker, coreAudio)
    #expect(coreAudio.mutedDeviceIDs == [1])
    coreAudio.mutedDeviceIDs = []

    ducker.captureDidStart()
    await waitForVolume(ducker)
    #expect(coreAudio.mutedDeviceIDs.isEmpty)

    ducker.captureWillStop()
    coreAudio.switchHeadsetModeLater()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == Self.playback)
    #expect(coreAudio.mutedDeviceIDs.isEmpty)

    ducker.restore()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == Self.playback)

    await startCapture(ducker, coreAudio)
    #expect(coreAudio.mutedDeviceIDs == [1])
  }

  @Test func userUnmuteRestoresVolumeWhenThePanelOpenedDuringAnotherCall() async throws {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset()
    coreAudio.switchHeadsetMode()
    coreAudio.anotherProcessUsesMicrophone = true
    let settings = makeSettings(headset: .mute)
    settings.keepsVolumeWhileMicrophoneInUse = false
    let ducker = makeDucker(settings, coreAudio)
    ducker.openPanel()
    await waitForVolume(ducker)
    await ducker.captureWillStart()
    ducker.captureDidStart()
    #expect(coreAudio.volumes[1] == [Self.main: 0])
    #expect(coreAudio.mutedDeviceIDs == [1])

    coreAudio.muteChanges.removeAll()
    coreAudio.unmuteHeadset()
    #expect(try await waitForCondition(timeout: .seconds(1)) { coreAudio.volumes[1] == Self.call })
    ducker.captureWillStop()
    await waitForVolume(ducker)
    await ducker.captureWillStart()
    ducker.captureDidStart()
    #expect(coreAudio.volumes[1] == Self.call)
    #expect(coreAudio.mutedDeviceIDs.isEmpty)
    #expect(!coreAudio.muteChanges.contains(true))

    ducker.restore()
    await waitForVolume(ducker)
    ducker.openPanel()
    await waitForVolume(ducker)
    #expect(coreAudio.mutedDeviceIDs == [1])
  }

  @Test func userUnmuteRestoresVolumeWithVoiceInputOffWhileThePanelStaysOpen() async throws {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset()
    let ducker = makeDucker(makeSettings(headset: .mute), coreAudio)
    await startCapture(ducker, coreAudio)
    ducker.captureWillStop()
    coreAudio.switchHeadsetModeLater()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == [1: 0, 2: 0])
    #expect(coreAudio.mutedDeviceIDs == [1])

    coreAudio.muteChanges.removeAll()
    coreAudio.unmuteHeadset()
    #expect(
      try await waitForCondition(timeout: .seconds(1)) { coreAudio.volumes[1] == Self.playback })
    await ducker.captureWillStart()
    coreAudio.switchHeadsetModeLater()
    ducker.captureDidStart()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == Self.call)
    #expect(coreAudio.mutedDeviceIDs.isEmpty)
    ducker.captureWillStop()
    coreAudio.switchHeadsetModeLater()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == Self.playback)
    #expect(coreAudio.mutedDeviceIDs.isEmpty)
    #expect(!coreAudio.muteChanges.contains(true))

    ducker.restore()
    await waitForVolume(ducker)
    await startCapture(ducker, coreAudio)
    #expect(coreAudio.mutedDeviceIDs == [1])
  }

  @Test(arguments: [false, true])
  func smallVolumeChangeAfterUnmutingStaysAfterClosing(recordsAgain: Bool) async throws {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset()
    let ducker = makeDucker(makeSettings(headset: .mute), coreAudio)
    ducker.openPanel()
    await waitForVolume(ducker)

    coreAudio.unmuteHeadset()
    try #require(
      try await waitForCondition(timeout: .seconds(1)) { coreAudio.volumes[1] == Self.playback })
    coreAudio.volumes[1]?[1] = 0.77
    if recordsAgain {
      await startCapture(ducker, coreAudio)
      ducker.captureWillStop()
    }
    ducker.restore()
    if recordsAgain { coreAudio.switchHeadsetModeLater() }
    await waitForVolume(ducker)

    #expect(coreAudio.volumes[1] == [1: 0.77, 2: 0.7])
  }

  @Test func volumeRoundedWhenUnmutingReturnsToOriginalVolumeOnClose() async throws {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset()
    let ducker = makeDucker(makeSettings(headset: .mute), coreAudio)
    ducker.openPanel()
    await waitForVolume(ducker)

    coreAudio.roundedVolumeForNextWrite[1] = 0.77
    coreAudio.unmuteHeadset()
    try #require(
      try await waitForCondition(timeout: .seconds(1)) { coreAudio.volumes[1]?[1] == 0.77 })
    ducker.restore()
    await waitForVolume(ducker)

    #expect(coreAudio.volumes[1] == Self.playback)
  }

  @Test func smallVolumeDifferenceWhileStillMutedRestoresOriginalVolume() async {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset()
    let ducker = makeDucker(makeSettings(headset: .mute), coreAudio)
    ducker.openPanel()
    await waitForVolume(ducker)
    #expect(coreAudio.mutedDeviceIDs == [1])
    coreAudio.volumes[1]?[1] = 0.02

    ducker.restore()
    await waitForVolume(ducker)

    #expect(coreAudio.volumes[1] == Self.playback)
  }

  @Test(arguments: [false, true])
  func zeroVolumeAfterUnmutingStaysAfterClosing(recorded: Bool) async throws {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset()
    let ducker = makeDucker(makeSettings(headset: .mute), coreAudio)
    if recorded {
      await startCapture(ducker, coreAudio)
      ducker.captureWillStop()
      coreAudio.switchHeadsetModeLater()
    } else {
      ducker.openPanel()
    }
    await waitForVolume(ducker)
    try #require(coreAudio.mutedDeviceIDs == [1])

    coreAudio.unmuteHeadset()
    try #require(
      try await waitForCondition(timeout: .seconds(1)) { coreAudio.volumes[1] == Self.playback })
    coreAudio.volumes[1]?[1] = 0
    ducker.restore()
    await waitForVolume(ducker)

    #expect(coreAudio.volumes[1] == [1: 0, 2: 0.7])
    #expect(coreAudio.mutedDeviceIDs.isEmpty)
  }

  @Test func headsetThatSwitchesSlowlyIsStillLowered() async {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset()
    let ducker = makeDucker(makeSettings(headset: .lower), coreAudio)

    await startCapture(ducker, coreAudio, switchingAfter: .seconds(5))

    #expect(coreAudio.volumes[1] == [Self.main: 0.07])
  }

  @Test(arguments: [HeadsetDucking.mute, .lower])
  func returningToTheHeadsetDuringCaptureLowersItAgain(headset: HeadsetDucking) async {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset()
    let ducker = makeDucker(makeSettings(headset: headset), coreAudio)
    await startCapture(ducker, coreAudio)

    coreAudio.defaultOutputDeviceID = 2
    ducker.handleOutputDeviceChanged()
    coreAudio.defaultOutputDeviceID = 1
    ducker.handleOutputDeviceChanged()
    await waitForVolume(ducker)
    #expect(coreAudio.mutedDeviceIDs == (headset == .mute ? [1] : []))
    if headset == .lower { #expect(coreAudio.volumes[1] == [Self.main: 0.07]) }

    ducker.captureWillStop()
    ducker.restore()
    coreAudio.switchHeadsetMode()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == Self.playback)
    #expect(coreAudio.mutedDeviceIDs.isEmpty)
  }

  @Test func headsetVolumeReturnsAfterItsMicrophoneWasChosenWithThePanelOpen() async {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset()
    let ducker = makeDucker(makeSettings(), coreAudio, microphoneUID: "built-in")
    ducker.openPanel()
    await waitForVolume(ducker)
    coreAudio.switchHeadsetMode()
    ducker.captureDidStart()
    ducker.captureWillStop()
    ducker.restore()

    coreAudio.onSleep = { _ in
      coreAudio.switchHeadsetMode()
      coreAudio.onSleep = nil
    }
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == Self.playback)
    #expect(coreAudio.mutedDeviceIDs.isEmpty)
  }

  @Test(arguments: [HeadsetDucking.mute, .lower])
  func headsetStaysLoweredWhenVoiceStopsWithThePanelOpen(headset: HeadsetDucking) async {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset()
    let ducker = makeDucker(makeSettings(headset: headset), coreAudio)
    await startCapture(ducker, coreAudio)

    ducker.captureWillStop()
    coreAudio.switchHeadsetMode()
    await waitForVolume(ducker)
    let level: Float = headset == .mute ? 0 : 0.05
    #expect(coreAudio.volumes[1] == [1: level, 2: level])
    #expect(coreAudio.mutedDeviceIDs == (headset == .mute ? [1] : []))

    await ducker.captureWillStart()
    coreAudio.switchHeadsetMode()
    ducker.captureDidStart()
    ducker.restore()
    coreAudio.switchHeadsetMode()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == Self.playback)
    #expect(coreAudio.mutedDeviceIDs.isEmpty)
  }

  @Test(arguments: [HeadsetDucking.mute, .lower], [1, 10])
  func reopeningBeforeTheHeadsetReturnsKeepsBothOriginalVolumes(
    headset: HeadsetDucking, reopenAfterSleeps: Int
  ) async {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset()
    let ducker = makeDucker(makeSettings(headset: headset), coreAudio)
    await startCapture(ducker, coreAudio)
    ducker.captureWillStop()
    ducker.restore()
    if reopenAfterSleeps > 1 { coreAudio.switchHeadsetMode() }

    var sleeps = 0
    coreAudio.onSleep = { _ in
      sleeps += 1
      if sleeps == reopenAfterSleeps {
        ducker.openPanel()
        coreAudio.onSleep = nil
        if reopenAfterSleeps == 1 { ducker.captureDidStart() }
      }
    }
    await waitForVolume(ducker)
    if reopenAfterSleeps > 1 {
      await ducker.captureWillStart()
      coreAudio.switchHeadsetMode()
      ducker.captureDidStart()
    }
    #expect(coreAudio.mutedDeviceIDs == (headset == .mute ? [1] : []))

    ducker.captureWillStop()
    ducker.restore()
    #expect(coreAudio.volumes[1] == Self.call)
    coreAudio.switchHeadsetMode()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == Self.playback)
    #expect(coreAudio.mutedDeviceIDs.isEmpty)
  }

  @Test(arguments: [HeadsetDucking.mute, .lower])
  func closingBeforeCaptureStartsRestoresTheHeadset(headset: HeadsetDucking) async {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset()
    let ducker = makeDucker(makeSettings(headset: headset), coreAudio)

    ducker.openPanel()
    await ducker.captureWillStart()
    ducker.captureWillStop()
    ducker.restore()
    await waitForVolume(ducker)

    #expect(coreAudio.volumes[1] == Self.playback)
    #expect(coreAudio.mutedDeviceIDs.isEmpty)
  }

  @Test(arguments: [HeadsetDucking.mute, .lower])
  func headsetIsUnmutedWhenACallHoldsItAndRestoredAfterTheCall(headset: HeadsetDucking) async {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset()
    let ducker = makeDucker(makeSettings(headset: headset), coreAudio)
    await startCapture(ducker, coreAudio)
    ducker.captureWillStop()
    ducker.restore()

    var waited = Duration.zero
    var endedCall = false
    coreAudio.onSleep = { duration in
      waited += duration
      guard waited > .seconds(10), !endedCall else { return }
      #expect(coreAudio.volumes[1] == Self.call)
      #expect(coreAudio.mutedDeviceIDs.isEmpty)
      coreAudio.switchHeadsetMode()
      endedCall = true
    }
    await waitForVolume(ducker)

    #expect(endedCall)
    #expect(coreAudio.volumes[1] == Self.playback)
    #expect(coreAudio.mutedDeviceIDs.isEmpty)
  }

  @Test(arguments: [HeadsetDucking.mute, .lower])
  func headsetAlreadyInCallModeIsRestoredWithoutWaiting(headset: HeadsetDucking) async {
    let settings = makeSettings(headset: headset)
    settings.keepsVolumeWhileMicrophoneInUse = false
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset()
    coreAudio.switchHeadsetMode()
    coreAudio.anotherProcessUsesMicrophone = true
    let ducker = makeDucker(settings, coreAudio)

    ducker.openPanel()
    await waitForVolume(ducker)
    ducker.captureDidStart()
    #expect(coreAudio.volumes[1] == [Self.main: headset == .mute ? 0 : 0.07])
    #expect(coreAudio.mutedDeviceIDs == (headset == .mute ? [1] : []))

    ducker.captureWillStop()
    ducker.restore()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == Self.call)
    #expect(coreAudio.mutedDeviceIDs.isEmpty)
  }

  @Test(arguments: [false, true])
  func reopeningAsPlaybackReturnsRestoresHeadsetAfterClosing(recordsAgain: Bool) async {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset()
    let ducker = makeDucker(makeSettings(headset: .mute), coreAudio)
    await startCapture(ducker, coreAudio)

    ducker.captureWillStop()
    ducker.restore()
    coreAudio.onSleep = { duration in
      guard duration == .milliseconds(20) else { return }
      coreAudio.onSleep = nil
      coreAudio.switchHeadsetMode()
      ducker.openPanel()
    }
    await waitForVolume(ducker)
    #expect(ducker.isDucked)
    await waitForVolume(ducker)
    #expect(coreAudio.mutedDeviceIDs == [1])

    if recordsAgain {
      await startCapture(ducker, coreAudio)
      ducker.captureWillStop()
    }
    ducker.restore()
    if recordsAgain { coreAudio.switchHeadsetModeLater() }
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == Self.playback)
    #expect(coreAudio.mutedDeviceIDs.isEmpty)
  }

  @Test func headsetMutedByTheUserIsNotTouched() async {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset()
    coreAudio.mutedDeviceIDs = [1]
    let ducker = makeDucker(makeSettings(headset: .mute), coreAudio)

    ducker.openPanel()
    await waitForVolume(ducker)
    ducker.restore()
    await waitForVolume(ducker)

    #expect(coreAudio.writes.isEmpty)
    #expect(coreAudio.muteChanges.isEmpty)
  }

  @Test(arguments: [HeadsetDucking.mute, .lower])
  func headsetMutedByTheUserStaysMutedAfterItsMicrophoneWasChosen(headset: HeadsetDucking) async {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset(microphoneUID: "headset-microphone")
    coreAudio.mutedDeviceIDs = [1]
    let voiceInput = makeVoiceInput(microphoneUID: "built-in")
    let ducker = makeDucker(makeSettings(headset: headset), coreAudio, voiceInput: voiceInput)
    ducker.openPanel()
    await ducker.captureWillStart()
    ducker.captureDidStart()
    await waitForVolume(ducker)

    ducker.captureWillStop()
    voiceInput.audioInputDeviceUID = "headset-microphone"
    await ducker.captureWillStart()
    coreAudio.switchHeadsetModeLater()
    ducker.captureDidStart()
    await waitForVolume(ducker)
    #expect(coreAudio.mutedDeviceIDs == (headset == .mute ? [1] : []))

    ducker.captureWillStop()
    ducker.restore()
    coreAudio.switchHeadsetModeLater()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == Self.playback)
    #expect(coreAudio.mutedDeviceIDs == [1])

    coreAudio.switchHeadsetMode()
    #expect(coreAudio.volumes[1] == Self.call)
    #expect(coreAudio.mutedDeviceIDs.isEmpty)
  }

  @Test(arguments: [HeadsetDucking.mute, .lower])
  func headsetMutedByTheUserStaysMutedWhenCallModePrecedesMicrophoneSelection(
    headset: HeadsetDucking
  ) async {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset(microphoneUID: "headset-microphone")
    coreAudio.mutedDeviceIDs = [1]
    let voiceInput = makeVoiceInput(microphoneUID: "built-in")
    let ducker = makeDucker(makeSettings(headset: headset), coreAudio, voiceInput: voiceInput)
    ducker.openPanel()
    await ducker.captureWillStart()
    ducker.captureDidStart()
    await waitForVolume(ducker)

    coreAudio.switchHeadsetMode()
    ducker.captureWillStop()
    voiceInput.audioInputDeviceUID = "headset-microphone"
    await ducker.captureWillStart()
    ducker.captureDidStart()
    ducker.captureWillStop()
    ducker.restore()
    coreAudio.switchHeadsetModeLater()
    await waitForVolume(ducker)

    #expect(coreAudio.volumes[1] == Self.playback)
    #expect(coreAudio.mutedDeviceIDs == [1])
  }

  @Test(arguments: [(0, 0), (0.05, 0.07), (0.3, 0.3)] as [(Float, Float)])
  func ongoingCallStaysAudibleWithAnotherMicrophone(level: Float, callVolume: Float) async {
    let settings = makeSettings(level: level)
    settings.keepsVolumeWhileMicrophoneInUse = false
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset(microphoneUID: "headset-microphone")
    coreAudio.switchHeadsetMode()
    coreAudio.anotherProcessUsesMicrophone = true
    let ducker = makeDucker(settings, coreAudio, microphoneUID: "built-in")

    ducker.openPanel()
    await waitForVolume(ducker)
    await ducker.captureWillStart()
    ducker.captureDidStart()
    #expect(coreAudio.volumes[1] == [Self.main: callVolume])
    #expect(coreAudio.mutedDeviceIDs.isEmpty)

    ducker.captureWillStop()
    ducker.restore()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == Self.call)
  }

  @Test(arguments: HeadsetDucking.allCases)
  func headsetOutputWithAnotherMicrophoneIsAlwaysLowered(headset: HeadsetDucking) async {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset(microphoneUID: "headset-microphone")
    let ducker = makeDucker(makeSettings(headset: headset), coreAudio, microphoneUID: "built-in")

    ducker.openPanel()
    await waitForVolume(ducker)
    ducker.captureDidStart()
    #expect(coreAudio.volumes[1] == [1: 0.05, 2: 0.05])
    ducker.captureWillStop()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == [1: 0.05, 2: 0.05])

    ducker.restore()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == Self.playback)
    #expect(coreAudio.muteChanges.isEmpty)
  }

  @Test func keptHeadsetIsNotTouched() async {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset()
    let ducker = makeDucker(makeSettings(headset: .keep), coreAudio)

    await startCapture(ducker, coreAudio)
    ducker.captureWillStop()
    ducker.restore()
    await waitForVolume(ducker)

    #expect(coreAudio.writes.isEmpty)
    #expect(coreAudio.muteChanges.isEmpty)
  }

  @Test func switchingFromKeptHeadsetToSpeakersLowersSpeakers() async {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset()
    coreAudio.volumes[2] = [Self.main: 0.6]
    let ducker = makeDucker(makeSettings(headset: .keep), coreAudio)

    ducker.openPanel()
    await waitForVolume(ducker)
    #expect(coreAudio.writes.isEmpty)
    coreAudio.defaultOutputDeviceID = 2
    ducker.handleOutputDeviceChanged()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes == [1: Self.playback, 2: [Self.main: 0.05]])

    coreAudio.defaultOutputDeviceID = 1
    ducker.handleOutputDeviceChanged()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes == [1: Self.playback, 2: [Self.main: 0.6]])
  }

  @Test func keptHeadsetFollowsMicrophoneChangesWithThePanelOpen() async {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset(microphoneUID: "headset-microphone")
    let voiceInput = makeVoiceInput(microphoneUID: "built-in")
    let ducker = makeDucker(makeSettings(headset: .keep), coreAudio, voiceInput: voiceInput)
    ducker.openPanel()
    await ducker.captureWillStart()
    ducker.captureDidStart()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == [1: 0.05, 2: 0.05])

    for _ in 0..<2 {
      ducker.captureWillStop()
      voiceInput.audioInputDeviceUID = "headset-microphone"
      await ducker.captureWillStart()
      #expect(coreAudio.volumes[1] == Self.playback)
      coreAudio.switchHeadsetMode()
      ducker.captureDidStart()
      #expect(coreAudio.volumes[1] == Self.call)

      ducker.captureWillStop()
      coreAudio.switchHeadsetMode()
      voiceInput.audioInputDeviceUID = "built-in"
      await ducker.captureWillStart()
      ducker.captureDidStart()
      await waitForVolume(ducker)
      #expect(coreAudio.volumes[1] == [1: 0.05, 2: 0.05])
    }

    ducker.restore()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == Self.playback)
    #expect(coreAudio.muteChanges.isEmpty)
  }

  @Test(arguments: [HeadsetDucking.mute, .lower])
  func otherAppsHearTheHeadsetInCallModeAfterCapture(headset: HeadsetDucking) async {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset()
    let ducker = makeDucker(makeSettings(headset: headset), coreAudio)
    await startCapture(ducker, coreAudio)
    ducker.captureWillStop()
    ducker.restore()
    coreAudio.switchHeadsetModeLater()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == Self.playback)
    #expect(coreAudio.mutedDeviceIDs.isEmpty)

    coreAudio.switchHeadsetMode()
    #expect(coreAudio.volumes[1] == Self.call)
    #expect(coreAudio.mutedDeviceIDs.isEmpty)
  }

  @Test(arguments: [HeadsetDucking.mute, .lower])
  func callMuteLeftByAnEarlySwitchIsRemovedWhenTheNextCallStarts(
    headset: HeadsetDucking
  ) async throws {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset()
    let ducker = makeDucker(makeSettings(headset: headset), coreAudio)
    await startCapture(ducker, coreAudio)
    ducker.captureWillStop()
    ducker.restore()
    coreAudio.switchHeadsetModeLater(after: .zero)
    await waitForVolume(ducker)
    #expect(coreAudio.isMutedInOtherMode)

    let listener = try #require(coreAudio.addedListeners.last)
    coreAudio.switchHeadsetMode()
    withUnsafePointer(to: listener.address) { listener.block(1, $0) }
    #expect(
      try await waitForCondition(timeout: .seconds(2)) { coreAudio.mutedDeviceIDs.isEmpty })
    #expect(coreAudio.volumes[1] == Self.call)
  }

  @Test(arguments: [0, 20, 40])
  func mutingRecoversFromTheSavedCallMuteAndKeepsALaterUserUnmute(muteDelay: Int) async throws {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset()
    let ducker = makeDucker(makeSettings(headset: .mute), coreAudio)
    ducker.openPanel()
    await ducker.captureWillStart()
    coreAudio.switchHeadsetModeWithStoredMute(
      after: .milliseconds(340), muteDelay: .milliseconds(muteDelay))
    ducker.captureDidStart()
    await waitForVolume(ducker)
    try #require(coreAudio.volumes[1]?[Self.main] != nil)
    try #require(coreAudio.onSleep == nil)
    try #require(coreAudio.mutedDeviceIDs == [1])

    let writesBeforeUnmute = coreAudio.muteChanges.count
    coreAudio.unmuteHeadset()
    ducker.captureWillStop()
    await ducker.captureWillStart()
    ducker.captureDidStart()
    await waitForVolume(ducker)
    #expect(coreAudio.mutedDeviceIDs.isEmpty)
    #expect(coreAudio.muteChanges.dropFirst(writesBeforeUnmute).allSatisfy { !$0 })
  }

  @Test(arguments: [0, 20, 40])
  func loweringClearsMuteReappliedAfterTheCallLayoutAppears(muteDelay: Int) async throws {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset()
    let ducker = makeDucker(makeSettings(level: 0.3), coreAudio)
    await startCapture(ducker, coreAudio)
    ducker.captureWillStop()
    ducker.setVoiceInputEnabled(false)
    coreAudio.switchHeadsetModeLater(after: .zero)
    await waitForVolume(ducker)
    try #require(coreAudio.isMutedInOtherMode)

    ducker.setVoiceInputEnabled(true)
    await ducker.captureWillStart()
    coreAudio.switchHeadsetModeWithStoredMute(
      after: .milliseconds(180), muteDelay: .milliseconds(muteDelay))
    ducker.captureDidStart()
    await waitForVolume(ducker)
    try #require(coreAudio.volumes[1]?[Self.main] != nil)
    try #require(coreAudio.onSleep == nil)
    #expect(try await waitForCondition(timeout: .milliseconds(300)) {
      coreAudio.mutedDeviceIDs.isEmpty
    })
  }

  @Test func callVolumeIsRestoredAgainWhenTheSavedVolumeArrivesLate() async throws {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset(microphoneUID: "headset-microphone")
    let ducker = makeDucker(makeSettings(), coreAudio, microphoneUID: "built-in")
    await closeAfterACallEnded(ducker, coreAudio)
    let listener = try #require(coreAudio.addedListeners.last)
    coreAudio.usesRealSleep = true
    coreAudio.switchHeadsetMode()
    withUnsafePointer(to: listener.address) { listener.block(1, $0) }
    try #require(await waitForCondition(timeout: .milliseconds(300)) {
      coreAudio.volumes[1] == Self.call
    })
    coreAudio.volumes[1] = [Self.main: 0.07]
    #expect(try await waitForCondition(timeout: .milliseconds(300)) {
      coreAudio.volumes[1] == Self.call
    })
  }

  @Test func unmuteRetriesWhenTheCallSwitchDropsTheFirstWrite() async throws {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset()
    let ducker = makeDucker(makeSettings(level: 0.3), coreAudio)
    await startCapture(ducker, coreAudio)
    ducker.captureWillStop()
    ducker.setVoiceInputEnabled(false)
    coreAudio.switchHeadsetModeLater(after: .zero)
    await waitForVolume(ducker)
    try #require(coreAudio.isMutedInOtherMode)

    ducker.setVoiceInputEnabled(true)
    await ducker.captureWillStart()
    coreAudio.switchHeadsetModeLater(after: .milliseconds(180)) {
      coreAudio.dropsCallRestorationWrites = true
      var elapsed = Duration.zero
      coreAudio.onSleep = { duration in
        elapsed += duration
        if elapsed >= .milliseconds(190) {
          coreAudio.dropsCallRestorationWrites = false
          coreAudio.onSleep = nil
        }
      }
    }
    ducker.captureDidStart()
    await waitForVolume(ducker)
    try #require(await waitForCondition(timeout: .seconds(2)) {
      coreAudio.mutedDeviceIDs.isEmpty
    })
    ducker.captureWillStop()
    coreAudio.switchHeadsetModeLater()
    ducker.restore()
    await waitForVolume(ducker)
  }

  @Test(arguments: [Float?.none, 0.08, 0.9])
  func rejectedCallVolumeRestorationKeepsALaterUserChange(userVolume: Float?) async throws {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset(microphoneUID: "headset-microphone")
    let ducker = makeDucker(makeSettings(), coreAudio, microphoneUID: "built-in")
    await closeAfterACallEnded(ducker, coreAudio)
    let listener = try #require(coreAudio.addedListeners.last)
    func notifyCallLayout() {
      withUnsafePointer(to: listener.address) { listener.block(1, $0) }
    }

    coreAudio.switchHeadsetMode()
    coreAudio.dropsCallRestorationWrites = true
    let writesBeforeRestoration = coreAudio.writes.count
    notifyCallLayout()
    try #require(await waitForCondition(timeout: .seconds(1)) {
      coreAudio.writes.count >= writesBeforeRestoration + 4
    })
    #expect(coreAudio.volumes[1] == [Self.main: 0.07])

    coreAudio.dropsCallRestorationWrites = false
    if let userVolume { coreAudio.volumes[1] = [Self.main: userVolume] }
    coreAudio.switchHeadsetMode()
    notifyCallLayout()
    try await Task.sleep(for: .milliseconds(20))
    coreAudio.switchHeadsetMode()
    notifyCallLayout()

    try #require(await waitForCondition(timeout: .seconds(1)) {
      coreAudio.removedListeners.contains { $0 === listener }
    })
    #expect(coreAudio.volumes[1] == [Self.main: userVolume ?? 0.5])
    let expectedWrites = userVolume == nil ? 5 : 4
    #expect(coreAudio.writes.count == writesBeforeRestoration + expectedWrites)
  }

  @Test func callVolumeRestorationSurvivesASavedVolumeArrivingAfterADroppedWrite() async throws {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset(microphoneUID: "headset-microphone")
    let ducker = makeDucker(makeSettings(), coreAudio, microphoneUID: "built-in")
    await closeAfterACallEnded(ducker, coreAudio)
    let listener = try #require(coreAudio.addedListeners.last)

    coreAudio.switchHeadsetMode()
    let savedVolumes = coreAudio.volumes[1]
    coreAudio.volumes[1] = [Self.main: 0.2]
    coreAudio.dropsCallRestorationWrites = true
    coreAudio.onSleep = { _ in
      coreAudio.onSleep = nil
      coreAudio.dropsCallRestorationWrites = false
      coreAudio.volumes[1] = savedVolumes
    }
    withUnsafePointer(to: listener.address) { listener.block(1, $0) }

    try #require(await waitForCondition(timeout: .seconds(1)) {
      coreAudio.removedListeners.contains { $0 === listener }
    })
    #expect(savedVolumes == [Self.main: 0.07])
    #expect(coreAudio.volumes[1] == [Self.main: 0.5])
  }

  @Test func callVolumeRestorationRetriesWhenTheCallSwitchDropsTheFirstWrite() async throws {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset(microphoneUID: "headset-microphone")
    let ducker = makeDucker(makeSettings(), coreAudio, microphoneUID: "built-in")
    await closeAfterACallEnded(ducker, coreAudio)
    let listener = try #require(coreAudio.addedListeners.last)
    coreAudio.switchHeadsetMode()
    coreAudio.dropsCallRestorationWrites = true
    coreAudio.onSleep = { _ in
      coreAudio.dropsCallRestorationWrites = false
      coreAudio.onSleep = nil
    }
    withUnsafePointer(to: listener.address) { listener.block(1, $0) }
    try #require(await waitForCondition(timeout: .seconds(2)) {
      coreAudio.volumes[1] == Self.call
    })
  }

  @Test func callMutedByTheUserStaysMutedWhenTheNextCallStarts() async throws {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset(microphoneUID: "headset-microphone")
    coreAudio.switchHeadsetMode()
    let voiceInput = makeVoiceInput(microphoneUID: "built-in")
    let ducker = makeDucker(makeSettings(headset: .mute), coreAudio, voiceInput: voiceInput)
    ducker.openPanel()
    await waitForVolume(ducker)

    coreAudio.mutedDeviceIDs = [1]
    voiceInput.audioInputDeviceUID = "headset-microphone"
    await ducker.captureWillStart()
    ducker.captureDidStart()
    await waitForVolume(ducker)

    ducker.captureWillStop()
    coreAudio.switchHeadsetMode()
    ducker.restore()
    await waitForVolume(ducker)

    let listener = try #require(coreAudio.addedListeners.last)
    coreAudio.switchHeadsetMode()
    withUnsafePointer(to: listener.address) { listener.block(1, $0) }
    try #require(
      await waitForCondition(timeout: .seconds(2)) { coreAudio.volumes[1] == Self.call })
    #expect(coreAudio.mutedDeviceIDs == [1])
    #expect(coreAudio.muteChanges.isEmpty)
  }

  @Test func mutedHeadsetIsMutedAgainWhenItSwitchesAfterCaptureStarts() async {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset()
    let ducker = makeDucker(makeSettings(headset: .mute), coreAudio)
    ducker.openPanel()
    await ducker.captureWillStart()
    ducker.captureDidStart()
    coreAudio.switchHeadsetModeLater(after: .zero)
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == Self.call)
    #expect(coreAudio.mutedDeviceIDs == [1])
  }

  @Test(arguments: [false, true])
  func callStartingWithPanelOpenKeepsVolumeUntilNextOpen(keepsVolume: Bool) async {
    let settings = makeSettings()
    settings.keepsVolumeWhileMicrophoneInUse = keepsVolume
    let coreAudio = CoreAudioSpy()
    coreAudio.volumes = [1: [Self.main: 0.8], 2: [Self.main: 0.6]]
    let ducker = makeDucker(settings, coreAudio)

    ducker.openPanel()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == [Self.main: 0.05])

    coreAudio.anotherProcessUsesMicrophone = true
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == [Self.main: keepsVolume ? 0.8 : 0.05])

    coreAudio.anotherProcessUsesMicrophone = false
    ducker.openPanel()
    coreAudio.defaultOutputDeviceID = 2
    ducker.handleOutputDeviceChanged()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == [Self.main: 0.8])
    #expect(coreAudio.volumes[2] == [Self.main: keepsVolume ? 0.6 : 0.05])

    ducker.restore()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[2] == [Self.main: 0.6])
    ducker.openPanel()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[2] == [Self.main: 0.05])
  }

  @Test(arguments: [false, true])
  func callAlreadyInProgressKeepsVolumeUntilNextOpen(keepsVolume: Bool) async {
    let settings = makeSettings()
    settings.keepsVolumeWhileMicrophoneInUse = keepsVolume
    let coreAudio = CoreAudioSpy()
    coreAudio.anotherProcessUsesMicrophone = true
    coreAudio.volumes = [1: [Self.main: 0.8], 2: [Self.main: 0.6]]
    let ducker = makeDucker(settings, coreAudio)

    ducker.openPanel()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == [Self.main: keepsVolume ? 0.8 : 0.05])

    coreAudio.anotherProcessUsesMicrophone = false
    coreAudio.defaultOutputDeviceID = 2
    ducker.handleOutputDeviceChanged()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == [Self.main: 0.8])
    #expect(coreAudio.volumes[2] == [Self.main: keepsVolume ? 0.6 : 0.05])

    ducker.restore()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[2] == [Self.main: 0.6])
    ducker.openPanel()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[2] == [Self.main: 0.05])
  }

  @Test func enablingVoiceDucksAfterCallThatBeganAndEndedWithVoiceOff() async {
    let settings = makeSettings(level: 0.3)
    settings.keepsVolumeWhileMicrophoneInUse = true
    let coreAudio = CoreAudioSpy()
    coreAudio.volumes[1] = [Self.main: 0.8]
    let ducker = makeDucker(settings, coreAudio)

    ducker.openPanel(voiceInputEnabled: false)
    coreAudio.anotherProcessUsesMicrophone = true
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == [Self.main: 0.8])
    coreAudio.anotherProcessUsesMicrophone = false
    #expect(coreAudio.writes.isEmpty)

    ducker.setVoiceInputEnabled(true)
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == [Self.main: 0.3])
  }

  @Test(arguments: [false, true])
  func voiceToggleAfterAnotherAppUsesTheMicrophoneKeepsVolumeUntilReopen(
    callAtOpen: Bool
  ) async {
    let settings = makeSettings()
    settings.keepsVolumeWhileMicrophoneInUse = true
    let coreAudio = CoreAudioSpy()
    coreAudio.anotherProcessUsesMicrophone = callAtOpen
    coreAudio.volumes[1] = [Self.main: 0.8]
    let ducker = makeDucker(settings, coreAudio)

    ducker.openPanel()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == [Self.main: callAtOpen ? 0.8 : 0.05])
    coreAudio.anotherProcessUsesMicrophone = true
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == [Self.main: 0.8])

    coreAudio.anotherProcessUsesMicrophone = false
    ducker.setVoiceInputEnabled(false)
    ducker.setVoiceInputEnabled(true)
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == [Self.main: 0.8])

    ducker.restore()
    ducker.openPanel()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == [Self.main: 0.05])
  }

  @Test(arguments: [HeadsetDucking.mute, .lower])
  func choosingTheHeadsetMicrophoneWithThePanelOpenAppliesTheHeadsetSetting(
    headset: HeadsetDucking
  ) async {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset(microphoneUID: "headset-microphone")
    let voiceInput = makeVoiceInput(microphoneUID: "built-in")
    let ducker = makeDucker(
      makeSettings(headset: headset), coreAudio, voiceInput: voiceInput)
    ducker.openPanel()
    await ducker.captureWillStart()
    ducker.captureDidStart()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == [1: 0.05, 2: 0.05])

    ducker.captureWillStop()
    voiceInput.audioInputDeviceUID = "headset-microphone"
    await ducker.captureWillStart()
    coreAudio.switchHeadsetModeLater {
      let level: Float = headset == .mute ? 0 : 0.05
      #expect(coreAudio.volumes[1] == [1: level, 2: level])
    }
    ducker.captureDidStart()
    await waitForVolume(ducker)
    #expect(coreAudio.mutedDeviceIDs == (headset == .mute ? [1] : []))
    #expect(coreAudio.volumes[1] == (headset == .mute ? Self.call : [Self.main: 0.07]))

    ducker.captureWillStop()
    voiceInput.audioInputDeviceUID = "built-in"
    coreAudio.switchHeadsetMode()
    await ducker.captureWillStart()
    ducker.captureDidStart()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == [1: 0.05, 2: 0.05])
    #expect(coreAudio.mutedDeviceIDs.isEmpty)

    ducker.restore()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == Self.playback)
    #expect(coreAudio.mutedDeviceIDs.isEmpty)
    coreAudio.switchHeadsetMode()
    #expect(coreAudio.volumes[1] == Self.call)
  }

  private func closeAfterACallEnded(
    _ ducker: OutputVolumeDucker, _ coreAudio: CoreAudioSpy
  ) async {
    coreAudio.switchHeadsetMode()
    ducker.openPanel()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == [Self.main: 0.07])
    coreAudio.switchHeadsetMode()
    ducker.restore()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == Self.playback)
  }

  @Test func callVolumeLeftLowReturnsWhenTheNextCallStarts() async throws {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset(microphoneUID: "headset-microphone")
    let ducker = makeDucker(makeSettings(), coreAudio, microphoneUID: "built-in")
    await closeAfterACallEnded(ducker, coreAudio)
    let listener = try #require(coreAudio.addedListeners.last)
    #expect(listener.objectID == 1)

    coreAudio.switchHeadsetMode()
    withUnsafePointer(to: listener.address) { listener.block(1, $0) }
    #expect(
      try await waitForCondition(timeout: .seconds(2)) { coreAudio.volumes[1] == Self.call })
    #expect(try await waitForCondition(timeout: .milliseconds(300)) {
      coreAudio.removedListeners.last === listener
    })
  }

  @Test func callVolumeLeftLowReturnsAfterTheNextCapture() async {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset(microphoneUID: "headset-microphone")
    let voiceInput = makeVoiceInput(microphoneUID: "built-in")
    let ducker = makeDucker(makeSettings(), coreAudio, voiceInput: voiceInput)
    await closeAfterACallEnded(ducker, coreAudio)

    voiceInput.audioInputDeviceUID = "headset-microphone"
    await startCapture(ducker, coreAudio)
    #expect(coreAudio.volumes[1] == [Self.main: 0.07])
    ducker.captureWillStop()
    ducker.restore()
    #expect(coreAudio.volumes[1] == Self.call)
    coreAudio.switchHeadsetModeLater()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == Self.playback)
    #expect(coreAudio.addedListeners.count == coreAudio.removedListeners.count)
  }

  @Test func bluetoothInputAndOutputOfOneHeadsetShareAnAddress() {
    let input = AudioDeviceListing.bluetoothAddress(inUID: "00-11-22-33-44-55:input")
    #expect(input == AudioDeviceListing.bluetoothAddress(inUID: "00-11-22-33-44-55:output"))
    #expect(input != AudioDeviceListing.bluetoothAddress(inUID: "00-11-22-33-44-66:output"))
  }
}
