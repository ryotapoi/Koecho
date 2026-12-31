import AVFAudio
import AudioToolbox
import KoechoCore

@MainActor
protocol SpeechMicrophoneCapturing: AnyObject {
  func start(deliver: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws
  func stop()
}

@MainActor
final class SpeechMicrophoneCapture: SpeechMicrophoneCapturing {
  private static let framesPerBuffer: UInt32 = 4096
  private static let bufferCount = 3

  let format: AVAudioFormat
  private let deviceUID: String
  private var queue: AudioQueueRef?

  init(deviceUID: String, sampleRate: Double) throws {
    guard sampleRate.isFinite, sampleRate > 0,
      let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)
    else { throw VoiceInputEngineError.noAudioInputDevice }
    self.format = format
    self.deviceUID = deviceUID
  }

  func start(deliver: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws {
    stop()
    let format = format
    var newQueue: AudioQueueRef?
    try check(
      AudioQueueNewInputWithDispatchQueue(
        &newQueue, format.streamDescription, 0,
        DispatchQueue(label: "SpeechMicrophoneCapture")
      ) { @Sendable queue, buffer, _, _, _ in
        if let audio = Self.copy(buffer, format: format) { deliver(audio) }
        AudioQueueEnqueueBuffer(queue, buffer, 0, nil)
      })
    guard let newQueue else { throw VoiceInputEngineError.noAudioInputDevice }
    queue = newQueue
    do {
      try withExtendedLifetime(deviceUID as CFString) { uid in
        var reference = Unmanaged.passUnretained(uid)
        try check(
          AudioQueueSetProperty(
            newQueue, kAudioQueueProperty_CurrentDevice, &reference,
            UInt32(MemoryLayout<Unmanaged<CFString>>.size)))
      }
      for _ in 0..<Self.bufferCount {
        var buffer: AudioQueueBufferRef?
        try check(
          AudioQueueAllocateBuffer(
            newQueue, Self.framesPerBuffer * format.streamDescription.pointee.mBytesPerFrame,
            &buffer))
        if let buffer { try check(AudioQueueEnqueueBuffer(newQueue, buffer, 0, nil)) }
      }
      try check(AudioQueueStart(newQueue, nil))
    } catch {
      stop()
      throw error
    }
  }

  func stop() {
    guard let queue else { return }
    self.queue = nil
    AudioQueueStop(queue, true)
    AudioQueueDispose(queue, true)
  }

  isolated deinit {
    stop()
  }

  private func check(_ status: OSStatus) throws {
    guard status == noErr else {
      throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
    }
  }

  private nonisolated static func copy(
    _ buffer: AudioQueueBufferRef, format: AVAudioFormat
  ) -> AVAudioPCMBuffer? {
    let byteCount = buffer.pointee.mAudioDataByteSize
    let frames = byteCount / format.streamDescription.pointee.mBytesPerFrame
    guard frames > 0, let audio = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
      let samples = audio.floatChannelData?[0]
    else { return nil }
    audio.frameLength = frames
    memcpy(samples, buffer.pointee.mAudioData, Int(byteCount))
    return audio
  }
}
