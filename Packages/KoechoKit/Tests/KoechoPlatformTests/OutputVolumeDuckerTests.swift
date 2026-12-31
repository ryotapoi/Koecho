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
    var defaultOutputDeviceID: AudioDeviceID? = 1
    var volumes: [AudioDeviceID: [AudioObjectPropertyElement: Float]] = [:]
    var readOnlyElements: [AudioDeviceID: Set<AudioObjectPropertyElement>] = [:]
    var writeFailures: [AudioDeviceID: Set<AudioObjectPropertyElement>] = [:]
    var writes: [(volume: Float, deviceID: AudioDeviceID, element: AudioObjectPropertyElement)] = []
    var mutedDeviceIDs: Set<AudioDeviceID> = []
    var muteChanges: [Bool] = []
    var addedListeners: [OutputVolumeDuckerListenerRegistration] = []
    var removedListeners: [OutputVolumeDuckerListenerRegistration] = []
    var onRemoveListener: (() -> Void)?
    var headphoneDeviceIDs: Set<AudioDeviceID> = []
    var headsetsByMicrophoneUID: [String?: AudioDeviceID] = [:]
    var anotherProcessUsesMicrophone = false
    var onSleep: ((Duration) -> Void)?
    private var otherModeVolumes: [AudioObjectPropertyElement: Float] = [:]

    func connectHeadset(microphoneUID: String? = nil) {
      headphoneDeviceIDs = [1]
      headsetsByMicrophoneUID = [microphoneUID: 1]
      volumes[1] = OutputVolumeDuckerTests.playback
      otherModeVolumes = OutputVolumeDuckerTests.call
    }

    func switchHeadsetMode() {
      let current = volumes[1] ?? [:]
      volumes[1] = otherModeVolumes
      otherModeVolumes = current
    }

    func makeOperations() -> OutputVolumeDuckerCoreAudio {
      OutputVolumeDuckerCoreAudio(
        defaultOutputDeviceID: { self.defaultOutputDeviceID },
        outputChannelCount: { UInt32(self.volumes[$0]?.keys.max() ?? 0) },
        supportsOutputVolumeOnElement: { deviceID, element in
          self.volumes[deviceID]?[element] != nil
            && self.readOnlyElements[deviceID]?.contains(element) != true
        },
        readOutputVolume: { deviceID, element in self.volumes[deviceID]?[element] },
        setOutputVolume: { volume, deviceID, element in
          self.writes.append((volume, deviceID, element))
          guard self.volumes[deviceID]?[element] != nil,
            self.writeFailures[deviceID]?.contains(element) != true
          else { return kAudioHardwareBadObjectError }
          self.volumes[deviceID]?[element] = volume
          return kAudioHardwareNoError
        },
        isMuted: { self.mutedDeviceIDs.contains($0) },
        setMute: { mute, deviceID in
          self.muteChanges.append(mute)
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
        isHeadphones: { self.headphoneDeviceIDs.contains($0) },
        isHeadsetWithMicrophone: { self.headsetsByMicrophoneUID[$1] == $0 },
        isMicrophoneActiveInAnotherProcess: { self.anotherProcessUsesMicrophone },
        sleep: { duration in
          try Task.checkCancellation()
          await Task.yield()
          try Task.checkCancellation()
          self.onSleep?(duration)
        }
      )
    }
  }

  private func makeSettings(
    enabled: Bool = true, level: Float = 0.05, headphones: HeadphoneDucking = .lower
  ) -> VolumeDuckingSettings {
    let settings = VolumeDuckingSettings(defaults: TemporaryDefaultsSuite().open())
    settings.isVolumeDuckingEnabled = enabled
    settings.volumeDuckingLevel = level
    settings.headphoneDucking = headphones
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

  private func startCapture(_ ducker: OutputVolumeDucker, _ coreAudio: CoreAudioSpy) async {
    ducker.duck()
    await ducker.captureWillStart()
    coreAudio.switchHeadsetMode()
    ducker.captureDidStart()
  }

  @Test func disabledDuckDoesNothing() async {
    let coreAudio = CoreAudioSpy()
    coreAudio.volumes[1] = [Self.main: 0.8]
    let ducker = makeDucker(makeSettings(enabled: false), coreAudio)
    ducker.duck()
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

    ducker.duck()
    await waitForVolume(ducker)
    ducker.restore()
    await waitForVolume(ducker)

    #expect(coreAudio.writes.isEmpty)
  }

  @Test func volumeRaisedByTheUserStaysWhenItWasNotLowered() async {
    let coreAudio = CoreAudioSpy()
    coreAudio.volumes[1] = [Self.main: 0.03]
    let ducker = makeDucker(makeSettings(), coreAudio)

    ducker.duck()
    await waitForVolume(ducker)
    coreAudio.volumes[1] = [Self.main: 0.5]
    ducker.restore()
    await waitForVolume(ducker)

    #expect(coreAudio.volumes[1] == [Self.main: 0.5])
  }

  @Test(arguments: [0.4, 0.9] as [Float])
  func reopeningWhileRestoringUsesTheNewLevel(level: Float) async {
    let coreAudio = CoreAudioSpy()
    coreAudio.volumes[1] = [Self.main: 0.8]
    let settings = makeSettings()
    let ducker = makeDucker(settings, coreAudio)
    ducker.duck()
    await waitForVolume(ducker)

    ducker.restore()
    settings.volumeDuckingLevel = level
    ducker.duck()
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

    ducker.duck()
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
    ducker.duck()
    await waitForVolume(ducker)

    var sleeps = 0
    coreAudio.onSleep = { _ in
      sleeps += 1
      if sleeps == 10 { ducker.duck() }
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

    ducker.duck()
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

    ducker.duck()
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

    ducker.duck()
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

    ducker.duck()
    ducker.duck()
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
    ducker.duck()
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

  @Test func listenerIsInstalledOnceAcrossDeviceChangesAndRemovedOnRestore() throws {
    let coreAudio = CoreAudioSpy()
    coreAudio.volumes = [1: [Self.main: 0.8], 2: [Self.main: 0.6]]
    let ducker = makeDucker(makeSettings(level: 0.3), coreAudio)

    ducker.duck()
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

    ducker.duck()
    ducker.restore()
    ducker.duck()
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
      ducker.duck()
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
    ducker?.duck()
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
      makeSettings(headphones: .mute), coreAudio, microphoneUID: microphoneUID)

    for _ in 0..<2 {
      ducker.duck()
      await ducker.captureWillStart()
      #expect(coreAudio.volumes[1] == [1: 0, 2: 0])
      #expect(coreAudio.mutedDeviceIDs == [1])

      coreAudio.switchHeadsetMode()
      ducker.captureDidStart()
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
    let ducker = makeDucker(makeSettings(headphones: .lower), coreAudio)

    for _ in 0..<2 {
      ducker.duck()
      await ducker.captureWillStart()
      #expect(coreAudio.volumes[1] == [1: 0.05, 2: 0.05])
      #expect(coreAudio.mutedDeviceIDs.isEmpty)

      coreAudio.switchHeadsetMode()
      ducker.captureDidStart()
      ducker.captureDidStart()
      #expect(coreAudio.volumes[1] == [Self.main: 0.05])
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

  @Test func headsetIsLoweredWhenItSwitchesAfterCaptureStarts() async {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset()
    let ducker = makeDucker(makeSettings(headphones: .lower), coreAudio)
    ducker.duck()
    await ducker.captureWillStart()
    ducker.captureDidStart()

    coreAudio.onSleep = { _ in
      coreAudio.switchHeadsetMode()
      coreAudio.onSleep = nil
    }
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == [Self.main: 0.05])

    ducker.captureWillStop()
    ducker.restore()
    #expect(coreAudio.volumes[1] == Self.call)
    coreAudio.switchHeadsetMode()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == Self.playback)
  }

  @Test(arguments: [HeadphoneDucking.mute, .lower])
  func returningToTheHeadsetDuringCaptureLowersItAgain(headphones: HeadphoneDucking) async {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset()
    let ducker = makeDucker(makeSettings(headphones: headphones), coreAudio)
    await startCapture(ducker, coreAudio)

    coreAudio.defaultOutputDeviceID = 2
    ducker.handleOutputDeviceChanged()
    coreAudio.defaultOutputDeviceID = 1
    ducker.handleOutputDeviceChanged()
    await waitForVolume(ducker)
    #expect(coreAudio.mutedDeviceIDs == (headphones == .mute ? [1] : []))
    if headphones == .lower { #expect(coreAudio.volumes[1] == [Self.main: 0.05]) }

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
    await startCapture(ducker, coreAudio)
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

  @Test(arguments: [HeadphoneDucking.mute, .lower])
  func headsetStaysLoweredWhenVoiceStopsWithThePanelOpen(headphones: HeadphoneDucking) async {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset()
    let ducker = makeDucker(makeSettings(headphones: headphones), coreAudio)
    await startCapture(ducker, coreAudio)

    ducker.captureWillStop()
    coreAudio.switchHeadsetMode()
    await waitForVolume(ducker)
    let level: Float = headphones == .mute ? 0 : 0.05
    #expect(coreAudio.volumes[1] == [1: level, 2: level])
    #expect(coreAudio.mutedDeviceIDs == (headphones == .mute ? [1] : []))

    await ducker.captureWillStart()
    coreAudio.switchHeadsetMode()
    ducker.captureDidStart()
    ducker.restore()
    coreAudio.switchHeadsetMode()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == Self.playback)
    #expect(coreAudio.mutedDeviceIDs.isEmpty)
  }

  @Test(arguments: [HeadphoneDucking.mute, .lower], [1, 10])
  func reopeningBeforeTheHeadsetReturnsKeepsBothOriginalVolumes(
    headphones: HeadphoneDucking, reopenAfterSleeps: Int
  ) async {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset()
    let ducker = makeDucker(makeSettings(headphones: headphones), coreAudio)
    await startCapture(ducker, coreAudio)
    ducker.captureWillStop()
    ducker.restore()
    if reopenAfterSleeps > 1 { coreAudio.switchHeadsetMode() }

    var sleeps = 0
    coreAudio.onSleep = { _ in
      sleeps += 1
      if sleeps == reopenAfterSleeps {
        ducker.duck()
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
    #expect(coreAudio.mutedDeviceIDs == (headphones == .mute ? [1] : []))

    ducker.captureWillStop()
    ducker.restore()
    #expect(coreAudio.volumes[1] == Self.call)
    coreAudio.switchHeadsetMode()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == Self.playback)
    #expect(coreAudio.mutedDeviceIDs.isEmpty)
  }

  @Test(arguments: [HeadphoneDucking.mute, .lower])
  func closingBeforeCaptureStartsRestoresTheHeadset(headphones: HeadphoneDucking) async {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset()
    let ducker = makeDucker(makeSettings(headphones: headphones), coreAudio)

    ducker.duck()
    await ducker.captureWillStart()
    ducker.captureWillStop()
    ducker.restore()
    await waitForVolume(ducker)

    #expect(coreAudio.volumes[1] == Self.playback)
    #expect(coreAudio.mutedDeviceIDs.isEmpty)
  }

  @Test(arguments: [HeadphoneDucking.mute, .lower])
  func headsetIsUnmutedWhenACallHoldsItAndRestoredAfterTheCall(headphones: HeadphoneDucking) async {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset()
    let ducker = makeDucker(makeSettings(headphones: headphones), coreAudio)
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

  @Test(arguments: [HeadphoneDucking.mute, .lower])
  func headsetAlreadyInCallModeIsRestoredWithoutWaiting(headphones: HeadphoneDucking) async {
    let settings = makeSettings(headphones: headphones)
    settings.keepsVolumeWhileMicrophoneInUse = false
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset()
    coreAudio.switchHeadsetMode()
    coreAudio.anotherProcessUsesMicrophone = true
    let ducker = makeDucker(settings, coreAudio)

    ducker.duck()
    await waitForVolume(ducker)
    ducker.captureDidStart()
    #expect(coreAudio.volumes[1] == [Self.main: headphones == .mute ? 0 : 0.05])
    #expect(coreAudio.mutedDeviceIDs == (headphones == .mute ? [1] : []))

    ducker.captureWillStop()
    ducker.restore()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == Self.call)
    #expect(coreAudio.mutedDeviceIDs.isEmpty)
  }

  @Test func headsetMutedByTheUserIsNotTouched() async {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset()
    coreAudio.mutedDeviceIDs = [1]
    let ducker = makeDucker(makeSettings(headphones: .mute), coreAudio)

    ducker.duck()
    await waitForVolume(ducker)
    ducker.restore()
    await waitForVolume(ducker)

    #expect(coreAudio.writes.isEmpty)
    #expect(coreAudio.muteChanges.isEmpty)
  }

  @Test(arguments: HeadphoneDucking.allCases)
  func headphonesWithAnotherMicrophoneAreLoweredUnlessKept(headphones: HeadphoneDucking) async {
    let coreAudio = CoreAudioSpy()
    coreAudio.headphoneDeviceIDs = [1]
    coreAudio.volumes[1] = [Self.main: 0.8]
    let ducker = makeDucker(
      makeSettings(headphones: headphones), coreAudio, microphoneUID: "built-in")
    let lowered: Float = headphones == .keep ? 0.8 : 0.05

    ducker.duck()
    await waitForVolume(ducker)
    ducker.captureDidStart()
    #expect(coreAudio.volumes[1] == [Self.main: lowered])
    ducker.captureWillStop()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == [Self.main: lowered])

    ducker.restore()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == [Self.main: 0.8])
    #expect(coreAudio.muteChanges.isEmpty)
  }

  @Test func keptHeadsetIsNotTouched() async {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset()
    let ducker = makeDucker(makeSettings(headphones: .keep), coreAudio)

    await startCapture(ducker, coreAudio)
    ducker.captureWillStop()
    ducker.restore()
    await waitForVolume(ducker)

    #expect(coreAudio.writes.isEmpty)
    #expect(coreAudio.muteChanges.isEmpty)
  }

  @Test func switchingFromHeadphonesToSpeakersLowersSpeakers() async {
    let coreAudio = CoreAudioSpy()
    coreAudio.headphoneDeviceIDs = [1]
    coreAudio.volumes = [1: [Self.main: 0.8], 2: [Self.main: 0.6]]
    let ducker = makeDucker(makeSettings(headphones: .keep), coreAudio)

    ducker.duck()
    await waitForVolume(ducker)
    #expect(coreAudio.writes.isEmpty)
    coreAudio.defaultOutputDeviceID = 2
    ducker.handleOutputDeviceChanged()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes == [1: [Self.main: 0.8], 2: [Self.main: 0.05]])

    coreAudio.defaultOutputDeviceID = 1
    ducker.handleOutputDeviceChanged()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes == [1: [Self.main: 0.8], 2: [Self.main: 0.6]])
  }

  @Test(arguments: [false, true])
  func callKeepsVolumeOnlyWhenEnabled(keepsVolume: Bool) async {
    let settings = makeSettings()
    settings.keepsVolumeWhileMicrophoneInUse = keepsVolume
    let coreAudio = CoreAudioSpy()
    coreAudio.anotherProcessUsesMicrophone = true
    coreAudio.volumes[1] = [Self.main: 0.8]
    let ducker = makeDucker(settings, coreAudio)

    ducker.duck()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == [Self.main: keepsVolume ? 0.8 : 0.05])
    ducker.restore()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == [Self.main: 0.8])

    coreAudio.anotherProcessUsesMicrophone = false
    ducker.duck()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == [Self.main: 0.05])
  }

  @Test(arguments: [HeadphoneDucking.mute, .lower])
  func choosingTheHeadsetMicrophoneWithThePanelOpenAppliesTheHeadsetSetting(
    headphones: HeadphoneDucking
  ) async {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset(microphoneUID: "headset-microphone")
    let voiceInput = makeVoiceInput(microphoneUID: "built-in")
    let ducker = makeDucker(
      makeSettings(headphones: headphones), coreAudio, voiceInput: voiceInput)
    ducker.duck()
    await ducker.captureWillStart()
    ducker.captureDidStart()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == [1: 0.05, 2: 0.05])

    ducker.captureWillStop()
    voiceInput.audioInputDeviceUID = "headset-microphone"
    await ducker.captureWillStart()
    let level: Float = headphones == .mute ? 0 : 0.05
    #expect(coreAudio.volumes[1] == [1: level, 2: level])
    coreAudio.switchHeadsetMode()
    ducker.captureDidStart()
    #expect(coreAudio.mutedDeviceIDs == (headphones == .mute ? [1] : []))
    #expect(coreAudio.volumes[1] == (headphones == .mute ? Self.call : [Self.main: 0.05]))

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
    ducker.duck()
    await waitForVolume(ducker)
    #expect(coreAudio.volumes[1] == [Self.main: 0.05])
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
    #expect(coreAudio.removedListeners.last === listener)
  }

  @Test func callVolumeLeftLowReturnsAfterTheNextCapture() async {
    let coreAudio = CoreAudioSpy()
    coreAudio.connectHeadset(microphoneUID: "headset-microphone")
    let voiceInput = makeVoiceInput(microphoneUID: "built-in")
    let ducker = makeDucker(makeSettings(), coreAudio, voiceInput: voiceInput)
    await closeAfterACallEnded(ducker, coreAudio)

    voiceInput.audioInputDeviceUID = "headset-microphone"
    await startCapture(ducker, coreAudio)
    #expect(coreAudio.volumes[1] == [Self.main: 0.05])
    ducker.captureWillStop()
    ducker.restore()
    #expect(coreAudio.volumes[1] == Self.call)
    coreAudio.switchHeadsetMode()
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
