import AudioToolbox
import Foundation
import Testing

@testable import KoechoPlatform

@MainActor
struct AudioInputLevelMonitorTests {
  @Test(arguments: [false, true])
  func overlappingRecognitionResumesOnlyAfterLastRelease(newRecognitionEndsFirst: Bool) {
    let access = AudioInputExclusiveAccess()
    let capture = Capture()
    let monitor = AudioInputLevelMonitor(
      exclusiveAccess: access, audioInput: (capture.start, capture.stop))
    monitor.start(deviceID: 11)
    let oldID = access.acquire()
    let newID = access.acquire()
    // A device change while recognition owns input must update the pending request.
    monitor.start(deviceID: 22)
    let firstID = newRecognitionEndsFirst ? newID : oldID
    let lastID = newRecognitionEndsFirst ? oldID : newID

    access.release(firstID)
    #expect(capture.deviceID == nil)
    #expect(capture.starts == [11])
    access.release(firstID)
    #expect(capture.deviceID == nil)
    #expect(capture.starts == [11])

    access.release(lastID)
    #expect(capture.deviceID == 22)
    #expect(capture.starts == [11, 22])
    access.release(lastID)
    access.release(firstID)
    #expect(capture.deviceID == 22)
    #expect(capture.starts == [11, 22])
    monitor.stop()
    #expect(!access.isInUse)
  }

  @Test(arguments: [false, true])
  func recognitionReleaseResumesRequestedCapture(recognitionFirst: Bool) {
    let access = AudioInputExclusiveAccess()
    let capture = Capture()
    let monitor = AudioInputLevelMonitor(
      exclusiveAccess: access, audioInput: (capture.start, capture.stop))
    var recognitionID: UUID
    if recognitionFirst {
      recognitionID = access.acquire()
      monitor.start(deviceID: 11)
    } else {
      monitor.start(deviceID: 11)
      recognitionID = access.acquire()
    }
    #expect(capture.deviceID == nil)
    #expect(access.isInUse)

    access.release(recognitionID)
    #expect(capture.deviceID == 11)
    #expect(access.isInUse)
    recognitionID = access.acquire()
    #expect(capture.deviceID == nil)
    access.release(recognitionID)
    #expect(capture.deviceID == 11)
    // A duplicate release must not clear the active monitor or restart its capture.
    access.release(recognitionID)
    #expect(capture.deviceID == 11)
    monitor.stop()
    #expect(!access.isInUse)
  }

  @Test func stoppedRequestDoesNotResumeButCanBeEnabledAgain() {
    let access = AudioInputExclusiveAccess()
    let capture = Capture()
    let monitor = AudioInputLevelMonitor(
      exclusiveAccess: access, audioInput: (capture.start, capture.stop))
    monitor.start(deviceID: 11)
    let recognitionID = access.acquire()
    // Used by both Settings disappearance and Voice off.
    monitor.stop()
    access.release(recognitionID)
    #expect(capture.deviceID == nil)
    #expect(!access.isInUse)
    monitor.start(deviceID: 22)
    #expect(capture.deviceID == 22)
  }

  @Test func pendingRequestUsesLatestTargetAndCanBeRemoved() {
    let access = AudioInputExclusiveAccess()
    let capture = Capture()
    let monitor = AudioInputLevelMonitor(
      exclusiveAccess: access, audioInput: (capture.start, capture.stop))
    var recognitionID = access.acquire()
    monitor.start(deviceID: 11)
    monitor.start(deviceID: 22)
    #expect(capture.deviceID == nil)
    #expect(access.isInUse)
    access.release(recognitionID)
    #expect(capture.deviceID == 22)
    recognitionID = access.acquire()
    // AudioDeviceManager tears down the request when no target remains.
    monitor.stop()
    access.release(recognitionID)
    #expect(capture.deviceID == nil)
  }

  @Test(arguments: [false, true])
  func ownerDestructionCancelsCaptureAndResume(recognitionActive: Bool) {
    let access = AudioInputExclusiveAccess()
    let capture = Capture()
    var monitor: AudioInputLevelMonitor? = AudioInputLevelMonitor(
      exclusiveAccess: access, audioInput: (capture.start, capture.stop))
    monitor?.start(deviceID: 11)
    let recognitionID = recognitionActive ? access.acquire() : nil
    monitor = nil
    #expect(capture.deviceID == nil)
    #expect(access.isInUse == recognitionActive)
    if let recognitionID { access.release(recognitionID) }
    #expect(capture.deviceID == nil)
    #expect(!access.isInUse)
  }

  @MainActor
  private final class Capture {
    var deviceID: AudioDeviceID?
    var starts: [AudioDeviceID?] = []
    var canStart = true
    var publishLevel: AudioInputLevelMonitor.PublishLevel?

    func start(
      _ deviceID: AudioDeviceID?, publishLevel: @escaping AudioInputLevelMonitor.PublishLevel
    ) -> Bool {
      starts.append(deviceID)
      guard canStart else { return false }
      self.deviceID = deviceID
      self.publishLevel = publishLevel
      return true
    }

    func stop() {
      deviceID = nil
      publishLevel = nil
    }
  }

  @Test func pendingCaptureCannotPublishOrStopAReentrantReplacement() {
    let access = AudioInputExclusiveAccess()
    var monitor: AudioInputLevelMonitor?
    var stops = 0
    var currentPublisher: AudioInputLevelMonitor.PublishLevel?
    monitor = AudioInputLevelMonitor(exclusiveAccess: access, audioInput: (
      start: { device, publish in
        publish(0.25)
        #expect(monitor?.inputLevel == 0)
        if device == 11 {
          monitor?.start(deviceID: 22)
          currentPublisher?(0.5)
          publish(0.75)
        } else {
          currentPublisher = publish
        }
        return true
      },
      stop: { stops += 1 }
    ))
    monitor?.start(deviceID: 11)
    #expect(stops == 0)
    #expect(access.isInUse)
    #expect(monitor?.inputLevel == 0.5)
    monitor?.stop()
    #expect(stops == 1)
    #expect(!access.isInUse)
    monitor = nil
  }

  @Test func lateLevelFromStoppedCaptureCannotReplaceZero() throws {
    let capture = Capture()
    let monitor = AudioInputLevelMonitor(
      exclusiveAccess: AudioInputExclusiveAccess(), audioInput: (capture.start, capture.stop))
    monitor.start(deviceID: 11)
    let publish = try #require(capture.publishLevel)
    publish(0.25)
    #expect(monitor.inputLevel == 0.25)

    monitor.stop()
    #expect(monitor.inputLevel == 0)
    publish(0.75)
    #expect(monitor.inputLevel == 0)
  }

  @Test(arguments: [false, true])
  func lateLevelCannotOverwriteCurrentCapture(resumingSameDevice: Bool) throws {
    let access = AudioInputExclusiveAccess()
    let capture = Capture()
    let monitor = AudioInputLevelMonitor(
      exclusiveAccess: access, audioInput: (capture.start, capture.stop))
    monitor.start(deviceID: 11)
    let publishOldLevel = try #require(capture.publishLevel)
    publishOldLevel(0.25)

    if resumingSameDevice {
      let recognitionID = access.acquire()
      #expect(monitor.inputLevel == 0)
      publishOldLevel(0.75)
      #expect(monitor.inputLevel == 0)
      access.release(recognitionID)
    } else {
      monitor.start(deviceID: 22)
    }
    #expect(monitor.inputLevel == 0)
    let publishCurrentLevel = try #require(capture.publishLevel)
    publishCurrentLevel(0.5)
    publishOldLevel(0.75)
    #expect(monitor.inputLevel == 0.5)
  }

  @Test func deviceListRefreshRetriesFailedCaptureWithoutRestartingAnActiveCapture() throws {
    let access = AudioInputExclusiveAccess()
    let capture = Capture()
    let monitor = AudioInputLevelMonitor(
      exclusiveAccess: access, audioInput: (capture.start, capture.stop))
    let manager = AudioDeviceManager(
      levelMonitor: monitor,
      enumerateDevices: { [] },
      resolveDeviceIDs: { _ in (11, nil) },
      configureVolumeMonitoring: { _, _ in }
    )
    capture.canStart = false
    manager.startMonitoring(deviceUID: "selected")
    #expect(capture.starts == [11])
    #expect(manager.inputLevel == 0)

    capture.canStart = true
    let recognitionID = access.acquire()
    manager.refreshDevices()
    #expect(capture.starts == [11])
    capture.canStart = false
    access.release(recognitionID)
    #expect(capture.starts == [11, 11])

    capture.canStart = true
    manager.refreshDevices()
    #expect(capture.starts == [11, 11, 11])
    let publish = try #require(capture.publishLevel)
    publish(0.5)
    manager.refreshDevices()
    #expect(capture.starts == [11, 11, 11])
    #expect(manager.inputLevel == 0.5)

    manager.setInputLevelMonitoring(false)
    manager.refreshDevices()
    #expect(capture.starts == [11, 11, 11])
    #expect(manager.inputLevel == 0)
  }

  @Test func stopWithoutStartKeepsInputLevelZero() {
    let monitor = AudioInputLevelMonitor()
    monitor.stop()
    #expect(monitor.inputLevel == 0)
  }

  @Test func inputLevelReturnsNilWithoutFrames() {
    withAudioBufferList(channels: [[1]]) { buffers in
      #expect(AudioInputLevelMonitor.inputLevel(buffers: buffers, frameCount: 0) == nil)
    }
  }

  @Test func inputLevelReturnsNilWithoutChannels() {
    withAudioBufferList(channels: []) { buffers in
      #expect(AudioInputLevelMonitor.inputLevel(buffers: buffers, frameCount: 1) == nil)
    }
  }

  @Test func inputLevelNormalizesSilenceToZero() {
    withAudioBufferList(channels: [[0, 0, 0]]) { buffers in
      #expect(AudioInputLevelMonitor.inputLevel(buffers: buffers, frameCount: 3) == 0)
    }
  }

  @Test func inputLevelNormalizesFullScaleSamplesToOne() {
    withAudioBufferList(channels: [[1, -1, 1]]) { buffers in
      #expect(AudioInputLevelMonitor.inputLevel(buffers: buffers, frameCount: 3) == 1)
    }
  }

  @Test func inputLevelNormalizesDecibelRange() {
    withAudioBufferList(channels: [[0.1, -0.1]]) { buffers in
      let level = AudioInputLevelMonitor.inputLevel(buffers: buffers, frameCount: 2)

      #expect(level != nil)
      #expect(isApproximately(level!, 2.0 / 3.0, tolerance: 0.0001))
    }
  }

  @Test func inputLevelAveragesAcrossChannels() {
    withAudioBufferList(channels: [[1, 0], [0, 0]]) { buffers in
      let level = AudioInputLevelMonitor.inputLevel(buffers: buffers, frameCount: 2)

      #expect(level != nil)
      #expect(isApproximately(level!, 0.8997, tolerance: 0.0001))
    }
  }

  @Test func shouldPublishLevelRequiresFiftyMilliseconds() {
    let lastUpdate = ContinuousClock.now

    #expect(
      !AudioInputLevelMonitor.shouldPublishLevel(
        now: lastUpdate + .milliseconds(49),
        lastUpdate: lastUpdate
      ))
    #expect(
      AudioInputLevelMonitor.shouldPublishLevel(
        now: lastUpdate + .milliseconds(50),
        lastUpdate: lastUpdate
      ))
  }

  private func withAudioBufferList<T>(
    channels: [[Float32]],
    _ body: (UnsafeMutableAudioBufferListPointer) -> T
  ) -> T {
    let buffers = AudioBufferList.allocate(maximumBuffers: max(channels.count, 1))
    buffers.count = channels.count

    var allocatedSamples: [UnsafeMutableBufferPointer<Float32>] = []
    allocatedSamples.reserveCapacity(channels.count)

    defer {
      for samples in allocatedSamples {
        samples.deallocate()
      }
      buffers.unsafeMutablePointer.deallocate()
    }

    for (index, channel) in channels.enumerated() {
      let samples = UnsafeMutableBufferPointer<Float32>.allocate(capacity: channel.count)
      _ = samples.initialize(from: channel)
      allocatedSamples.append(samples)

      buffers[index] = AudioBuffer(
        mNumberChannels: 1,
        mDataByteSize: UInt32(channel.count * MemoryLayout<Float32>.size),
        mData: UnsafeMutableRawPointer(samples.baseAddress)
      )
    }

    return body(buffers)
  }

  private func isApproximately(_ lhs: Float, _ rhs: Float, tolerance: Float) -> Bool {
    abs(lhs - rhs) <= tolerance
  }
}
