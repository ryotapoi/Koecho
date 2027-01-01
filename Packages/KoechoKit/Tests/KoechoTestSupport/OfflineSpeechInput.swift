import AVFoundation
import Foundation

@MainActor
public final class OfflineSpeechInput {
  private static let framesPerBuffer: AVAudioFrameCount = 4096
  private static let playbackSpeed = 4.0

  private var file: AVAudioFile
  private var recording: Recording?

  public init(_ url: URL) throws {
    file = try Self.open(url)
  }

  public func prepare(_ url: URL) throws {
    file = try Self.open(url)
  }

  public var format: AVAudioFormat { file.processingFormat }

  public var isRunning: Bool { recording?.file === file }

  public func start(deliver: @escaping @Sendable (AVAudioPCMBuffer) -> Void) {
    recording = Recording(file: file, deliver: deliver)
  }

  public func stop() {
    recording = nil
  }

  public func returnHeadsetToPlayback() {}

  public func play(trailingSilenceSeconds: Double = 1) async throws {
    let file = file
    let format = file.processingFormat
    let frames = Self.framesPerBuffer
    let totalFrames = file.length + AVAudioFramePosition(format.sampleRate * trailingSilenceSeconds)
    let interval = Duration.seconds(Double(frames) / format.sampleRate / Self.playbackSpeed)
    for _ in stride(from: 0, to: totalFrames, by: Int(frames)) {
      try Task.checkCancellation()
      guard let recording, recording.file === file else { throw PlaybackError.notRunning }
      recording.deliver(try Self.nextBuffer(of: file, frames: frames))
      try await Task.sleep(for: interval)
    }
  }

  private static func open(_ url: URL) throws -> AVAudioFile {
    let file = try AVAudioFile(
      forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
    guard file.length > 0 else { throw PlaybackError.emptyFile(url) }
    return file
  }

  private static func nextBuffer(
    of file: AVAudioFile, frames: AVAudioFrameCount
  ) throws -> AVAudioPCMBuffer {
    guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames),
      let channels = buffer.floatChannelData
    else { throw PlaybackError.bufferAllocationFailed }
    if file.framePosition < file.length { try file.read(into: buffer, frameCount: frames) }
    let audioFrames = Int(buffer.frameLength)
    buffer.frameLength = frames
    for channel in 0..<Int(file.processingFormat.channelCount) {
      channels[channel].advanced(by: audioFrames)
        .update(repeating: 0, count: Int(frames) - audioFrames)
    }
    return buffer
  }

  private struct Recording {
    let file: AVAudioFile
    let deliver: @Sendable (AVAudioPCMBuffer) -> Void
  }

  private enum PlaybackError: Error {
    case emptyFile(URL)
    case bufferAllocationFailed
    case notRunning
  }
}
