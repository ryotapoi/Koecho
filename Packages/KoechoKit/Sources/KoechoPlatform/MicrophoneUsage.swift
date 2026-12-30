import CoreAudio
import Foundation

enum MicrophoneUsage {
  static func isActiveInAnotherProcess() -> Bool {
    let ownProcessID = ProcessInfo.processInfo.processIdentifier
    return processObjects().contains { process in
      isRunningInput(process) && processID(of: process) != ownProcessID
    }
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

  private static func globalAddress(_ selector: AudioObjectPropertySelector)
    -> AudioObjectPropertyAddress
  {
    AudioObjectPropertyAddress(
      mSelector: selector,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
  }
}
