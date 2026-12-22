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
        }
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

  @Test func disabledDuckDoesNothing() {
    let settings = makeSettings(enabled: false)
    let coreAudio = CoreAudioSpy()
    coreAudio.defaultOutputDeviceID = 1
    coreAudio.volumes[1] = [kAudioObjectPropertyElementMain: 0.8]
    let ducker = OutputVolumeDucker(settings: settings, coreAudio: coreAudio.makeOperations())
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
    let ducker = OutputVolumeDucker(settings: settings, coreAudio: coreAudio.makeOperations())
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
    let ducker = OutputVolumeDucker(settings: settings, coreAudio: coreAudio.makeOperations())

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
    let ducker = OutputVolumeDucker(settings: settings, coreAudio: coreAudio.makeOperations())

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
    let ducker = OutputVolumeDucker(settings: settings, coreAudio: coreAudio.makeOperations())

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
    let ducker = OutputVolumeDucker(settings: settings, coreAudio: coreAudio.makeOperations())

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
    let ducker = OutputVolumeDucker(settings: settings, coreAudio: coreAudio.makeOperations())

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
    let ducker = OutputVolumeDucker(settings: settings, coreAudio: coreAudio.makeOperations())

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
    let ducker = OutputVolumeDucker(settings: settings, coreAudio: coreAudio.makeOperations())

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
    let ducker = OutputVolumeDucker(settings: settings, coreAudio: coreAudio.makeOperations())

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
    let ducker = OutputVolumeDucker(settings: settings, coreAudio: coreAudio.makeOperations())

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
      let ducker = OutputVolumeDucker(settings: settings, coreAudio: coreAudio.makeOperations())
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
    var ducker: OutputVolumeDucker? = OutputVolumeDucker(
      settings: settings, coreAudio: coreAudio.makeOperations())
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

}
