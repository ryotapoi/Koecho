import CoreAudio
import Foundation

enum MicrophoneUsage {
  static func isActiveInAnotherProcess() -> Bool {
    otherProcessObjects().contains(where: isRunningInput)
  }

  static func otherProcessObjects() -> [AudioObjectID] {
    let ownProcessID = ProcessInfo.processInfo.processIdentifier
    return processObjects().filter { processID(of: $0) != ownProcessID }
  }

  private static func processObjects() -> [AudioObjectID] {
    let system = AudioObjectID(kAudioObjectSystemObject)
    var address = globalAddress(kAudioHardwarePropertyProcessObjectList)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0
    else { return [] }
    let stride = MemoryLayout<AudioObjectID>.size
    var processes = [AudioObjectID](repeating: kAudioObjectUnknown, count: Int(size) / stride)
    guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &processes) == noErr
    else { return [] }
    return Array(processes.prefix(Int(size) / stride))
  }

  private static func isRunningInput(_ process: AudioObjectID) -> Bool {
    var address = globalAddress(kAudioProcessPropertyIsRunningInput)
    var isRunning: UInt32 = 0
    var size = UInt32(MemoryLayout<UInt32>.size)
    return AudioObjectGetPropertyData(process, &address, 0, nil, &size, &isRunning) == noErr
      && isRunning != 0
  }

  private static func processID(of process: AudioObjectID) -> pid_t? {
    var address = globalAddress(kAudioProcessPropertyPID)
    var processID: pid_t = 0
    var size = UInt32(MemoryLayout<pid_t>.size)
    guard AudioObjectGetPropertyData(process, &address, 0, nil, &size, &processID) == noErr
    else { return nil }
    return processID
  }

  static func globalAddress(_ selector: AudioObjectPropertySelector)
    -> AudioObjectPropertyAddress
  {
    AudioObjectPropertyAddress(
      mSelector: selector,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
  }
}

@MainActor
final class MicrophoneUsageObservation {
  private let onChange: @MainActor () -> Void
  private var processListListener: OutputVolumeDuckerListenerRegistration?
  private var inputListeners: [AudioObjectID: OutputVolumeDuckerListenerRegistration] = [:]

  init(onChange: @escaping @MainActor () -> Void) {
    self.onChange = onChange
    processListListener = observe(
      AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList
    ) { $0.refreshProcessListeners() }
    refreshProcessListeners()
  }

  func cancel() {
    if let processListListener {
      self.processListListener = nil
      OutputVolumeDuckerCoreAudio.live.removePropertyListener(processListListener)
    }
    for listener in inputListeners.values {
      OutputVolumeDuckerCoreAudio.live.removePropertyListener(listener)
    }
    inputListeners.removeAll()
  }

  private func refreshProcessListeners() {
    let processes = Set(MicrophoneUsage.otherProcessObjects())
    for (process, listener) in inputListeners where !processes.contains(process) {
      OutputVolumeDuckerCoreAudio.live.removePropertyListener(listener)
      inputListeners.removeValue(forKey: process)
    }
    for process in processes where inputListeners[process] == nil {
      inputListeners[process] = observe(process, kAudioProcessPropertyIsRunningInput) {
        $0.onChange()
      }
    }
    onChange()
  }

  private func observe(
    _ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
    change: @escaping @MainActor @Sendable (MicrophoneUsageObservation) -> Void
  ) -> OutputVolumeDuckerListenerRegistration {
    let listener = OutputVolumeDuckerListenerRegistration(
      objectID: object, address: MicrophoneUsage.globalAddress(selector), queue: .main
    ) { [weak self] _, _ in
      Task { @MainActor [weak self] in
        guard let self, processListListener != nil else { return }
        change(self)
      }
    }
    OutputVolumeDuckerCoreAudio.live.addPropertyListener(listener)
    return listener
  }
}
