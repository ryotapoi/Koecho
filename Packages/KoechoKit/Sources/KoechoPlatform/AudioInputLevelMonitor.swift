import AudioToolbox
import CoreAudio
import Foundation
import KoechoCore
import Observation
import os

@MainActor @Observable
final class AudioInputLevelMonitor {
  typealias PublishLevel = @MainActor @Sendable (Float) -> Void

  private let logger = Logger(subsystem: Logger.koechoSubsystem, category: "AudioInputLevelMonitor")
  @ObservationIgnored private let exclusiveAccess: AudioInputExclusiveAccess

  @ObservationIgnored private var resumeID: AsyncOperationToken?
  @ObservationIgnored private var captureOwner = AsyncOperationOwner()
  @ObservationIgnored private var activeCapture: (id: AsyncOperationToken, auhal: AUHALCapture?)?
  @ObservationIgnored private var requestedDeviceID: AudioDeviceID?
  @ObservationIgnored private let audioInput:
    (
      start: (AudioDeviceID?, @escaping PublishLevel) -> Bool, stop: () -> Void
    )?

  private(set) var inputLevel: Float = 0

  private final class AUHALCapture {
    let unit: AudioComponentInstance
    let buffers: UnsafeMutableAudioBufferListPointer
    let publishLevel: PublishLevel
    var lastLevelUpdate = ContinuousClock.now

    init(
      unit: AudioComponentInstance,
      buffers: UnsafeMutableAudioBufferListPointer,
      publishLevel: @escaping PublishLevel
    ) {
      self.unit = unit
      self.buffers = buffers
      self.publishLevel = publishLevel
    }

    deinit {
      for buffer in buffers {
        free(buffer.mData)
      }
      buffers.unsafeMutablePointer.deallocate()
    }
  }

  init(
    exclusiveAccess: AudioInputExclusiveAccess = .shared,
    audioInput: (start: (AudioDeviceID?, @escaping PublishLevel) -> Bool, stop: () -> Void)? = nil
  ) {
    self.exclusiveAccess = exclusiveAccess
    self.audioInput = audioInput
  }

  nonisolated static func inputLevel(
    buffers: UnsafeMutableAudioBufferListPointer,
    frameCount: Int
  ) -> Float? {
    guard frameCount > 0, buffers.count > 0 else { return nil }

    var sumOfSquares: Float = 0
    for ch in 0..<buffers.count {
      guard let data = buffers[ch].mData else { continue }
      let samples = data.assumingMemoryBound(to: Float32.self)
      for frame in 0..<frameCount {
        let sample = samples[frame]
        sumOfSquares += sample * sample
      }
    }

    let rms = sqrtf(sumOfSquares / Float(frameCount * buffers.count))
    let db = 20 * log10f(max(rms, 1e-7))
    return max(0, min(1, (db + 60) / 60))
  }

  nonisolated static func shouldPublishLevel(
    now: ContinuousClock.Instant,
    lastUpdate: ContinuousClock.Instant
  ) -> Bool {
    now - lastUpdate >= .milliseconds(50)
  }

  func start(deviceID: AudioDeviceID?) {
    stop()

    requestedDeviceID = deviceID
    resumeID = exclusiveAccess.resumeMonitoringOnRelease { [weak self] in
      self?.resumeIfRequested()
    }
    resumeIfRequested()
  }

  func resumeIfRequested() {
    guard resumeID != nil, captureOwner.current == nil, !exclusiveAccess.isInUse else { return }
    let id = captureOwner.begin()
    defer {
      if activeCapture == nil {
        captureOwner.applyIfCurrent(id) { captureOwner.invalidate() }
      }
    }
    let publishLevel: PublishLevel = { [weak self] level in
      guard let self else { return }
      id.applyIfCurrent(activeCapture?.id) { inputLevel = level }
    }
    let auhal: AUHALCapture?
    if let audioInput {
      guard audioInput.start(requestedDeviceID, publishLevel) else { return }
      auhal = nil
    } else {
      guard let capture = startAudioInput(deviceID: requestedDeviceID, publishLevel: publishLevel)
      else { return }
      auhal = capture
    }
    guard captureOwner.owns(id) else {
      if auhal != nil || activeCapture == nil { stopAudioInput(auhal) }
      return
    }
    activeCapture = (id, auhal)
    exclusiveAccess.markAsActive(id: id) { [weak self] in
      self?.stopCapture()
    }
  }

  private func startAudioInput(
    deviceID: AudioDeviceID?, publishLevel: @escaping PublishLevel
  ) -> AUHALCapture? {
    let effectiveDeviceID =
      deviceID ?? AudioDeviceListing.defaultInputDeviceID() ?? kAudioObjectUnknown
    guard effectiveDeviceID != kAudioObjectUnknown else {
      logger.warning("No input device available for level monitoring")
      return nil
    }

    logger.info(
      "Starting level monitoring AUHAL (deviceID: \(effectiveDeviceID, privacy: .public))")

    var desc = AudioComponentDescription(
      componentType: kAudioUnitType_Output,
      componentSubType: kAudioUnitSubType_HALOutput,
      componentManufacturer: kAudioUnitManufacturer_Apple,
      componentFlags: 0,
      componentFlagsMask: 0
    )
    guard let component = AudioComponentFindNext(nil, &desc) else {
      logger.warning("AUHAL component not found")
      return nil
    }

    var unit: AudioComponentInstance?
    guard AudioComponentInstanceNew(component, &unit) == noErr, let unit else {
      logger.warning("Failed to create AUHAL instance")
      return nil
    }

    var initialized = false
    var started = false
    var capture: AUHALCapture?
    defer {
      if !started {
        withExtendedLifetime(capture) {
          if initialized { AudioUnitUninitialize(unit) }
          AudioComponentInstanceDispose(unit)
        }
      }
    }

    let inputBus: AudioUnitElement = 1
    let outputBus: AudioUnitElement = 0
    let sizeOfUInt32 = UInt32(MemoryLayout<UInt32>.size)

    var enableInput: UInt32 = 1
    guard
      AudioUnitSetProperty(
        unit, kAudioOutputUnitProperty_EnableIO,
        kAudioUnitScope_Input, inputBus,
        &enableInput, sizeOfUInt32
      ) == noErr
    else {
      logger.warning("Failed to enable AUHAL input")
      return nil
    }

    var disableOutput: UInt32 = 0
    guard
      AudioUnitSetProperty(
        unit, kAudioOutputUnitProperty_EnableIO,
        kAudioUnitScope_Output, outputBus,
        &disableOutput, sizeOfUInt32
      ) == noErr
    else {
      logger.warning("Failed to disable AUHAL output")
      return nil
    }

    // The device must be set after enabling IO and before AudioUnitInitialize.
    var devID = effectiveDeviceID
    guard
      AudioUnitSetProperty(
        unit, kAudioOutputUnitProperty_CurrentDevice,
        kAudioUnitScope_Global, 0,
        &devID, UInt32(MemoryLayout<AudioDeviceID>.size)
      ) == noErr
    else {
      logger.warning("Failed to set AUHAL input device")
      return nil
    }

    var deviceFormat = AudioStreamBasicDescription()
    var formatSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
    guard
      AudioUnitGetProperty(
        unit, kAudioUnitProperty_StreamFormat,
        kAudioUnitScope_Input, inputBus,
        &deviceFormat, &formatSize
      ) == noErr, deviceFormat.mChannelsPerFrame > 0
    else {
      logger.warning("Failed to get AUHAL device format or no channels")
      return nil
    }

    var desiredFormat = AudioStreamBasicDescription(
      mSampleRate: deviceFormat.mSampleRate,
      mFormatID: kAudioFormatLinearPCM,
      mFormatFlags: kAudioFormatFlagsNativeFloatPacked | kLinearPCMFormatFlagIsNonInterleaved,
      mBytesPerPacket: UInt32(MemoryLayout<Float32>.size),
      mFramesPerPacket: 1,
      mBytesPerFrame: UInt32(MemoryLayout<Float32>.size),
      mChannelsPerFrame: deviceFormat.mChannelsPerFrame,
      mBitsPerChannel: UInt32(MemoryLayout<Float32>.size * 8),
      mReserved: 0
    )
    guard
      AudioUnitSetProperty(
        unit, kAudioUnitProperty_StreamFormat,
        kAudioUnitScope_Output, inputBus,
        &desiredFormat, UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
      ) == noErr
    else {
      logger.warning("Failed to set AUHAL desired format")
      return nil
    }

    let channelCount = Int(desiredFormat.mChannelsPerFrame)
    var maxFrames: UInt32 = 4096
    var maxFramesSize = UInt32(MemoryLayout<UInt32>.size)
    AudioUnitGetProperty(
      unit, kAudioUnitProperty_MaximumFramesPerSlice,
      kAudioUnitScope_Global, 0,
      &maxFrames, &maxFramesSize
    )

    let abl = AudioBufferList.allocate(maximumBuffers: channelCount)
    abl.count = channelCount
    for i in 0..<channelCount {
      let byteSize = desiredFormat.mBytesPerFrame * maxFrames
      abl[i] = AudioBuffer(
        mNumberChannels: 1,
        mDataByteSize: byteSize,
        mData: malloc(Int(byteSize))
      )
    }
    let input = AUHALCapture(unit: unit, buffers: abl, publishLevel: publishLevel)
    capture = input

    var callbackStruct = AURenderCallbackStruct(
      inputProc: Self.auhalInputCallback,
      inputProcRefCon: Unmanaged.passUnretained(input).toOpaque()
    )
    guard
      AudioUnitSetProperty(
        unit, kAudioOutputUnitProperty_SetInputCallback,
        kAudioUnitScope_Global, 0,
        &callbackStruct, UInt32(MemoryLayout<AURenderCallbackStruct>.size)
      ) == noErr
    else {
      logger.warning("Failed to set AUHAL input callback")
      return nil
    }

    guard AudioUnitInitialize(unit) == noErr else {
      logger.warning("Failed to initialize AUHAL")
      return nil
    }
    initialized = true

    guard AudioOutputUnitStart(unit) == noErr else {
      logger.warning("Failed to start AUHAL")
      return nil
    }

    started = true
    logger.info("Level monitoring AUHAL started")
    return input
  }

  func stop() {
    if let resumeID { exclusiveAccess.cancelMonitoringResume(resumeID) }
    resumeID = nil
    requestedDeviceID = nil
    stopCapture()
  }

  private func stopCapture() {
    captureOwner.invalidate()
    guard let activeCapture else { return }
    self.activeCapture = nil
    inputLevel = 0
    stopAudioInput(activeCapture.auhal)
    exclusiveAccess.clearActive(activeCapture.id)
    logger.info("Level monitoring AUHAL stopped")
  }

  private func stopAudioInput(_ capture: AUHALCapture?) {
    if let audioInput {
      audioInput.stop()
    } else if let capture {
      AudioOutputUnitStop(capture.unit)
      AudioUnitUninitialize(capture.unit)
      AudioComponentInstanceDispose(capture.unit)
    }
  }

  isolated deinit {
    stop()
  }

  // C-compatible AUHAL input callback. Runs on the audio I/O thread.
  // Must not allocate memory, take locks, or do ObjC messaging.
  private nonisolated static let auhalInputCallback: AURenderCallback = {
    (
      inRefCon: UnsafeMutableRawPointer,
      ioActionFlags: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
      inTimeStamp: UnsafePointer<AudioTimeStamp>,
      inBusNumber: UInt32,
      inNumberFrames: UInt32,
      ioData: UnsafeMutablePointer<AudioBufferList>?
    ) -> OSStatus in

    let capture = Unmanaged<AUHALCapture>.fromOpaque(inRefCon).takeUnretainedValue()
    let abl = capture.buffers

    let bytesPerFrame = UInt32(MemoryLayout<Float32>.size)
    for i in 0..<abl.count {
      abl[i].mDataByteSize = bytesPerFrame * inNumberFrames
    }

    let status = AudioUnitRender(
      capture.unit, ioActionFlags, inTimeStamp,
      inBusNumber, inNumberFrames,
      abl.unsafeMutablePointer
    )
    guard status == noErr else { return status }

    guard
      let normalized = AudioInputLevelMonitor.inputLevel(
        buffers: abl,
        frameCount: Int(inNumberFrames)
      )
    else {
      return noErr
    }

    let now = ContinuousClock.now
    guard AudioInputLevelMonitor.shouldPublishLevel(now: now, lastUpdate: capture.lastLevelUpdate)
    else {
      return noErr
    }
    capture.lastLevelUpdate = now

    let publishLevel = capture.publishLevel
    Task { @MainActor in
      publishLevel(normalized)
    }

    return noErr
  }
}
