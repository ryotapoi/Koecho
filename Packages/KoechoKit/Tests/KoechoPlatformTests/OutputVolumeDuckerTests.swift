import CoreAudio
import Foundation
import KoechoCore
import KoechoTestSupport
import Synchronization
import Testing

@testable import KoechoPlatform

@MainActor
struct OutputVolumeDuckerTests {
  @MainActor
  private final class CoreAudioSpy {
    var defaultOutputDeviceID: AudioDeviceID?
    var channelCounts: [AudioDeviceID: UInt32] = [:]
    var volumes: [AudioDeviceID: [AudioObjectPropertyElement: Float]] = [:]
    var readOnlyElements: [AudioDeviceID: Set<AudioObjectPropertyElement>] = [:]
    var writeFailures: [AudioDeviceID: [AudioObjectPropertyElement: OSStatus]] = [:]
    var writes: [(volume: Float, deviceID: AudioDeviceID, element: AudioObjectPropertyElement)] = []
    var addedListeners: [OutputVolumeDuckerListenerRegistration] = []
    var removedListeners: [OutputVolumeDuckerListenerRegistration] = []
    var onRemoveListener: (() -> Void)?
    var headphoneDeviceIDs: Set<AudioDeviceID> = []
    var bluetoothMicrophoneUIDs: Set<String?> = []
    var anotherProcessUsesMicrophone = false

    func makeOperations() -> OutputVolumeDuckerCoreAudio {
      OutputVolumeDuckerCoreAudio(
        defaultOutputDeviceID: { self.defaultOutputDeviceID },
        outputChannelCount: { self.channelCounts[$0, default: 0] },
        supportsOutputVolumeOnElement: { deviceID, element in
          self.volumes[deviceID]?[element] != nil
            && self.readOnlyElements[deviceID]?.contains(element) != true
        },
        readOutputVolume: { deviceID, element in self.volumes[deviceID]?[element] },
        setOutputVolume: { volume, deviceID, element in
          self.writes.append((volume, deviceID, element))
          if let status = self.writeFailures[deviceID]?[element] { return status }
          self.volumes[deviceID]?[element] = volume
          return kAudioHardwareNoError
        },
        addPropertyListener: { self.addedListeners.append($0) },
        removePropertyListener: {
          self.removedListeners.append($0)
          self.onRemoveListener?()
        },
        isHeadphones: { self.headphoneDeviceIDs.contains($0) },
        usesBluetoothMicrophone: { self.bluetoothMicrophoneUIDs.contains($0) },
        isMicrophoneActiveInAnotherProcess: { self.anotherProcessUsesMicrophone }
      )
    }
  }

  private func makeSettings(enabled: Bool = false, level: Float = 0.05) -> VolumeDuckingSettings {
    let defaults = TemporaryDefaultsSuite().open()
    let settings = VolumeDuckingSettings(defaults: defaults)
    settings.isVolumeDuckingEnabled = enabled
    settings.volumeDuckingLevel = level
    return settings
  }

  private func makeDucker(
    _ settings: VolumeDuckingSettings, _ coreAudio: CoreAudioSpy, microphoneUID: String? = nil
  ) -> OutputVolumeDucker {
    let voiceInput = VoiceInputSettings(defaults: TemporaryDefaultsSuite().open())
    voiceInput.audioInputDeviceUID = microphoneUID
    return OutputVolumeDucker(
      settings: settings, voiceInput: voiceInput, coreAudio: coreAudio.makeOperations())
  }

  @Test func disabledDuckDoesNothing() {
    let settings = makeSettings(enabled: false)
    let coreAudio = CoreAudioSpy()
    coreAudio.defaultOutputDeviceID = 1
    coreAudio.volumes[1] = [kAudioObjectPropertyElementMain: 0.8]
    let ducker = makeDucker(settings, coreAudio)
    ducker.duck()
    #expect(ducker.isDucked == false)
    #expect(coreAudio.writes.isEmpty)
    #expect(coreAudio.addedListeners.isEmpty)
    #expect(coreAudio.removedListeners.isEmpty)
  }

  @Test func restoreWhenNotDuckedDoesNothing() {
    let settings = makeSettings(enabled: true)
    let coreAudio = CoreAudioSpy()
    coreAudio.defaultOutputDeviceID = 1
    coreAudio.volumes[1] = [kAudioObjectPropertyElementMain: 0.8]
    let ducker = makeDucker(settings, coreAudio)
    ducker.restore()
    #expect(ducker.isDucked == false)
    #expect(coreAudio.writes.isEmpty)
    #expect(coreAudio.addedListeners.isEmpty)
    #expect(coreAudio.removedListeners.isEmpty)
  }

  @Test func enabledDuckUsesTheLowerOfCurrentVolumeAndLevel() {
    let settings = makeSettings(enabled: true, level: 0.5)
    let coreAudio = CoreAudioSpy()
    coreAudio.defaultOutputDeviceID = 1
    coreAudio.volumes[1] = [kAudioObjectPropertyElementMain: 0.25]
    let ducker = makeDucker(settings, coreAudio)

    ducker.duck()

    #expect(ducker.isDucked == true)
    #expect(coreAudio.writes.map(\.volume) == [])

    ducker.restore()

    #expect(ducker.isDucked == false)
    #expect(coreAudio.writes.map(\.volume) == [])
  }

  @Test func writableMainVolumeTakesPriorityOverChannels() {
    let settings = makeSettings(enabled: true, level: 0.3)
    let coreAudio = CoreAudioSpy()
    let main = kAudioObjectPropertyElementMain
    coreAudio.defaultOutputDeviceID = 1
    coreAudio.channelCounts[1] = 2
    coreAudio.volumes[1] = [main: 0.8, 1: 0.7, 2: 0.6]
    let ducker = makeDucker(settings, coreAudio)

    ducker.duck()
    #expect(coreAudio.volumes[1] == [main: 0.3, 1: 0.7, 2: 0.6])

    ducker.restore()
    #expect(coreAudio.volumes[1] == [main: 0.8, 1: 0.7, 2: 0.6])
    #expect(coreAudio.writes.map(\.element) == [main, main])
  }

  @Test func channelVolumesAreLoweredAndRestoredIndividually() {
    let settings = makeSettings(enabled: true, level: 0.3)
    let coreAudio = CoreAudioSpy()
    coreAudio.defaultOutputDeviceID = 1
    coreAudio.channelCounts[1] = 4
    coreAudio.volumes[1] = [1: 0.8, 2: 0.6, 3: 0.2, 4: 0.7]
    coreAudio.readOnlyElements[1] = [4]
    let ducker = makeDucker(settings, coreAudio)

    ducker.duck()
    #expect(coreAudio.volumes[1] == [1: 0.3, 2: 0.3, 3: 0.2, 4: 0.7])

    ducker.restore()
    #expect(coreAudio.volumes[1] == [1: 0.8, 2: 0.6, 3: 0.2, 4: 0.7])
    #expect(Set(coreAudio.writes.map(\.element)) == [1, 2])
  }

  @Test func readOnlyMainVolumeFallsBackToWritableChannels() {
    let settings = makeSettings(enabled: true, level: 0)
    let coreAudio = CoreAudioSpy()
    let main = kAudioObjectPropertyElementMain
    coreAudio.defaultOutputDeviceID = 1
    coreAudio.channelCounts[1] = 2
    coreAudio.volumes[1] = [main: 0.9, 1: 0.8, 2: 0.6]
    coreAudio.readOnlyElements[1] = [main]
    let ducker = makeDucker(settings, coreAudio)

    ducker.duck()
    #expect(coreAudio.volumes[1] == [main: 0.9, 1: 0, 2: 0])

    ducker.restore()
    #expect(coreAudio.volumes[1] == [main: 0.9, 1: 0.8, 2: 0.6])
    #expect(Set(coreAudio.writes.map(\.element)) == [1, 2])
  }

  @Test(arguments: [false, true])
  func writeFailuresDoNotPreventRestoringOtherChannels(switchDevice: Bool) {
    let settings = makeSettings(enabled: true, level: 0.3)
    let coreAudio = CoreAudioSpy()
    let main = kAudioObjectPropertyElementMain
    coreAudio.defaultOutputDeviceID = 1
    coreAudio.channelCounts[1] = 3
    coreAudio.volumes[1] = [1: 0.7, 2: 0.8, 3: 0.6]
    coreAudio.volumes[2] = [main: 0.9]
    coreAudio.writeFailures[1] = [1: kAudioHardwareBadObjectError]
    let ducker = makeDucker(settings, coreAudio)

    ducker.duck()
    #expect(coreAudio.volumes[1] == [1: 0.7, 2: 0.3, 3: 0.3])

    coreAudio.volumes[1]?[1] = 0.5
    coreAudio.writeFailures[1] = [2: kAudioHardwareBadObjectError]
    if switchDevice {
      coreAudio.defaultOutputDeviceID = 2
      ducker.handleOutputDeviceChanged()
      #expect(ducker.isDucked)
      #expect(coreAudio.volumes[2] == [main: 0.3])
    }
    ducker.restore()

    #expect(coreAudio.volumes[1] == [1: 0.5, 2: 0.3, 3: 0.6])
    #expect(
      coreAudio.writes.filter { $0.deviceID == 1 && $0.element == 2 }.map(\.volume) == [0.3, 0.8])
    #expect(coreAudio.volumes[2] == [main: 0.9])
    #expect(!ducker.isDucked)
    #expect(coreAudio.removedListeners.count == 1)
  }

  @Test(arguments: [nil as AudioDeviceID?, 1])
  func supportedOutputIsDuckedWhenItBecomesAvailable(initialDeviceID: AudioDeviceID?) {
    let settings = makeSettings(enabled: true, level: 0.3)
    let coreAudio = CoreAudioSpy()
    coreAudio.defaultOutputDeviceID = initialDeviceID
    coreAudio.channelCounts = [1: 2, 2: 1]
    coreAudio.volumes[2] = [1: 0.8]
    let ducker = makeDucker(settings, coreAudio)

    ducker.duck()
    ducker.duck()

    #expect(coreAudio.addedListeners.count == 1)
    #expect(coreAudio.writes.isEmpty)

    coreAudio.defaultOutputDeviceID = 2
    ducker.handleOutputDeviceChanged()

    #expect(coreAudio.volumes[2]?[1] == 0.3)

    ducker.restore()

    #expect(coreAudio.writes.map(\.volume) == [0.3, 0.8])
    #expect(coreAudio.writes.map(\.deviceID) == [2, 2])
    #expect(coreAudio.writes.map(\.element) == [1, 1])
    #expect(coreAudio.removedListeners.count == 1)
    #expect(coreAudio.removedListeners.first === coreAudio.addedListeners.first)
  }

  @Test func outputDeviceChangeRestoresOldDeviceAndDucksNewDevice() {
    let settings = makeSettings(enabled: true, level: 0.3)
    let coreAudio = CoreAudioSpy()
    coreAudio.defaultOutputDeviceID = 1
    coreAudio.channelCounts[2] = 1
    coreAudio.volumes[1] = [kAudioObjectPropertyElementMain: 0.8]
    coreAudio.volumes[2] = [1: 0.6]
    let ducker = makeDucker(settings, coreAudio)

    ducker.duck()

    coreAudio.defaultOutputDeviceID = 2
    ducker.handleOutputDeviceChanged()

    #expect(ducker.isDucked == true)
    #expect(coreAudio.writes.count == 3)
    #expect(coreAudio.writes[0].volume == 0.3)
    #expect(coreAudio.writes[0].deviceID == 1)
    #expect(coreAudio.writes[0].element == kAudioObjectPropertyElementMain)
    #expect(coreAudio.writes[1].volume == 0.8)
    #expect(coreAudio.writes[1].deviceID == 1)
    #expect(coreAudio.writes[1].element == kAudioObjectPropertyElementMain)
    #expect(coreAudio.writes[2].volume == 0.3)
    #expect(coreAudio.writes[2].deviceID == 2)
    #expect(coreAudio.writes[2].element == 1)

    ducker.restore()

    #expect(ducker.isDucked == false)
    #expect(coreAudio.writes.last?.volume == 0.6)
    #expect(coreAudio.writes.last?.deviceID == 2)
    #expect(coreAudio.writes.last?.element == 1)
  }

  @Test func listenerIsInstalledOnceAcrossDeviceChangesAndRemovedOnRestore() throws {
    let settings = makeSettings(enabled: true, level: 0.3)
    let coreAudio = CoreAudioSpy()
    coreAudio.defaultOutputDeviceID = 1
    coreAudio.volumes[1] = [kAudioObjectPropertyElementMain: 0.8]
    coreAudio.volumes[2] = [kAudioObjectPropertyElementMain: 0.6]
    let ducker = makeDucker(settings, coreAudio)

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
    let settings = makeSettings(enabled: true, level: 0.3)
    let coreAudio = CoreAudioSpy()
    coreAudio.defaultOutputDeviceID = 1
    coreAudio.volumes[1] = [kAudioObjectPropertyElementMain: 0.8]
    let ducker = makeDucker(settings, coreAudio)

    ducker.duck()
    ducker.restore()
    ducker.duck()
    ducker.restore()

    #expect(coreAudio.addedListeners.count == 2)
    #expect(coreAudio.removedListeners.count == 2)
    #expect(coreAudio.addedListeners[0] === coreAudio.removedListeners[0])
    #expect(coreAudio.addedListeners[1] === coreAudio.removedListeners[1])
  }

  @Test func deinitRestoresVolumeAndRemovesListenerThroughInjectedCoreAudio() {
    let settings = makeSettings(enabled: true, level: 0.3)
    let coreAudio = CoreAudioSpy()
    coreAudio.defaultOutputDeviceID = 1
    coreAudio.channelCounts[1] = 2
    coreAudio.volumes[1] = [1: 0.8, 2: 0.6]
    weak var weakDucker: OutputVolumeDucker?

    do {
      let ducker = makeDucker(settings, coreAudio)
      weakDucker = ducker
      ducker.duck()
      #expect(coreAudio.volumes[1] == [1: 0.3, 2: 0.3])
    }

    #expect(weakDucker == nil)
    #expect(coreAudio.volumes[1] == [1: 0.8, 2: 0.6])
    #expect(coreAudio.addedListeners.count == 1)
    #expect(coreAudio.removedListeners.count == 1)
    #expect(coreAudio.addedListeners.first === coreAudio.removedListeners.first)
  }

  @Test func offActorReleaseRestoresVolumeAndRemovesTheRegisteredListener() async {
    let settings = makeSettings(enabled: true, level: 0.3)
    let coreAudio = CoreAudioSpy()
    coreAudio.defaultOutputDeviceID = 1
    coreAudio.volumes[1] = [kAudioObjectPropertyElementMain: 0.8]
    var ducker: OutputVolumeDucker? = makeDucker(settings, coreAudio)
    ducker?.duck()
    let owner = Mutex(ducker)
    ducker = nil

    await withCheckedContinuation { continuation in
      coreAudio.onRemoveListener = { continuation.resume() }
      Task.detached {
        owner.withLock { $0 = nil }
      }
    }

    #expect(coreAudio.volumes[1]?[kAudioObjectPropertyElementMain] == 0.8)
    #expect(coreAudio.removedListeners.count == 1)
    #expect(coreAudio.addedListeners.first === coreAudio.removedListeners.first)
  }

  @Test(arguments: [nil as String?, "headset-microphone"])
  func headsetIsLoweredOnlyWhileItsMicrophoneIsCapturing(microphoneUID: String?) {
    let coreAudio = CoreAudioSpy()
    let main = kAudioObjectPropertyElementMain
    let playbackVolumes: [AudioObjectPropertyElement: Float] = [1: 0.75, 2: 0.75]
    coreAudio.bluetoothMicrophoneUIDs = [microphoneUID]
    coreAudio.defaultOutputDeviceID = 1
    coreAudio.channelCounts[1] = 2
    coreAudio.volumes[1] = playbackVolumes
    let ducker = makeDucker(
      makeSettings(enabled: true), coreAudio, microphoneUID: microphoneUID)

    for _ in 0..<2 {
      ducker.duck()
      #expect(coreAudio.volumes[1] == playbackVolumes)

      coreAudio.volumes[1] = [main: 0.5]
      ducker.captureDidStart()
      #expect(coreAudio.volumes[1] == [main: 0.05])

      ducker.captureWillStop()
      #expect(coreAudio.volumes[1] == [main: 0.5])

      coreAudio.volumes[1] = playbackVolumes
      ducker.restore()
      #expect(coreAudio.volumes[1] == playbackVolumes)
    }
  }

  @Test func headsetVolumeSurvivesRecognizerRebuildWithoutStoppingCapture() {
    let coreAudio = CoreAudioSpy()
    let main = kAudioObjectPropertyElementMain
    coreAudio.bluetoothMicrophoneUIDs = [nil]
    coreAudio.defaultOutputDeviceID = 1
    coreAudio.volumes[1] = [main: 0.5]
    let ducker = makeDucker(makeSettings(enabled: true), coreAudio)

    ducker.duck()
    ducker.captureDidStart()
    ducker.captureDidStart()
    #expect(coreAudio.writes.map(\.volume) == [0.05])

    ducker.captureWillStop()
    #expect(coreAudio.volumes[1] == [main: 0.5])
  }

  @Test func headsetIsNotLoweredBeforeCaptureAfterCancellation() {
    let coreAudio = CoreAudioSpy()
    let main = kAudioObjectPropertyElementMain
    coreAudio.bluetoothMicrophoneUIDs = [nil]
    coreAudio.defaultOutputDeviceID = 1
    coreAudio.volumes[1] = [main: 0.5]
    let ducker = makeDucker(makeSettings(enabled: true), coreAudio)

    ducker.duck()
    ducker.captureDidStart()
    ducker.restore()
    #expect(coreAudio.volumes[1] == [main: 0.5])

    ducker.duck()
    #expect(coreAudio.volumes[1] == [main: 0.5])
  }

  @Test(arguments: [false, true], [false, true])
  func headphonesKeepVolumeOnlyWhenEnabled(keepsVolume: Bool, bluetoothMicrophone: Bool) {
    let settings = makeSettings(enabled: true)
    settings.keepsHeadphoneVolume = keepsVolume
    let coreAudio = CoreAudioSpy()
    let main = kAudioObjectPropertyElementMain
    coreAudio.bluetoothMicrophoneUIDs = bluetoothMicrophone ? [nil] : []
    coreAudio.headphoneDeviceIDs = [1]
    coreAudio.defaultOutputDeviceID = 1
    coreAudio.volumes[1] = [main: 0.8]
    let ducker = makeDucker(settings, coreAudio)

    ducker.duck()
    ducker.captureDidStart()
    #expect(coreAudio.volumes[1] == [main: keepsVolume ? 0.8 : 0.05])

    ducker.captureWillStop()
    ducker.restore()
    #expect(coreAudio.volumes[1] == [main: 0.8])
  }

  @Test func switchingFromHeadphonesToSpeakersLowersSpeakers() {
    let coreAudio = CoreAudioSpy()
    let main = kAudioObjectPropertyElementMain
    coreAudio.headphoneDeviceIDs = [1]
    coreAudio.defaultOutputDeviceID = 1
    coreAudio.volumes = [1: [main: 0.8], 2: [main: 0.6]]
    let ducker = makeDucker(makeSettings(enabled: true), coreAudio)

    ducker.duck()
    #expect(coreAudio.writes.isEmpty)
    coreAudio.defaultOutputDeviceID = 2
    ducker.handleOutputDeviceChanged()
    #expect(coreAudio.volumes == [1: [main: 0.8], 2: [main: 0.05]])

    coreAudio.defaultOutputDeviceID = 1
    ducker.handleOutputDeviceChanged()
    #expect(coreAudio.volumes == [1: [main: 0.8], 2: [main: 0.6]])
  }

  @Test func otherMicrophonesKeepVolumeLoweredUntilRestore() {
    let coreAudio = CoreAudioSpy()
    let main = kAudioObjectPropertyElementMain
    coreAudio.bluetoothMicrophoneUIDs = ["headset-microphone"]
    coreAudio.defaultOutputDeviceID = 1
    coreAudio.volumes[1] = [main: 0.8]
    let ducker = makeDucker(makeSettings(enabled: true), coreAudio, microphoneUID: "built-in")

    ducker.duck()
    #expect(coreAudio.volumes[1] == [main: 0.05])
    ducker.captureDidStart()
    ducker.captureWillStop()
    #expect(coreAudio.volumes[1] == [main: 0.05])
    ducker.restore()
    #expect(coreAudio.volumes[1] == [main: 0.8])
    #expect(coreAudio.writes.count == 2)
  }

  @Test(arguments: [false, true], [false, true])
  func callKeepsVolumeOnlyWhenEnabled(keepsVolume: Bool, bluetoothMicrophone: Bool) {
    let settings = makeSettings(enabled: true)
    settings.keepsVolumeWhileMicrophoneInUse = keepsVolume
    let coreAudio = CoreAudioSpy()
    let main = kAudioObjectPropertyElementMain
    coreAudio.bluetoothMicrophoneUIDs = bluetoothMicrophone ? [nil] : []
    coreAudio.anotherProcessUsesMicrophone = true
    coreAudio.defaultOutputDeviceID = 1
    coreAudio.volumes[1] = [main: 0.8]
    let ducker = makeDucker(settings, coreAudio)

    ducker.duck()
    ducker.captureDidStart()
    #expect(coreAudio.volumes[1] == [main: keepsVolume ? 0.8 : 0.05])

    ducker.captureWillStop()
    ducker.restore()
    #expect(coreAudio.volumes[1] == [main: 0.8])

    coreAudio.anotherProcessUsesMicrophone = false
    ducker.duck()
    ducker.captureDidStart()
    #expect(coreAudio.volumes[1] == [main: 0.05])
  }
}
