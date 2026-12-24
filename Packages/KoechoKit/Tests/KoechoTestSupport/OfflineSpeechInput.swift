import AVFoundation
import Foundation
import Synchronization

@MainActor
public final class OfflineSpeechInput {
  private static let framesPerRender: AVAudioFrameCount = 4096
  private static let speedWithoutDroppingTapBuffers = 4.0

  private var source: Source
  private weak var engine: AVAudioEngine?
  private var configuredSource: Source?

  public init(_ file: URL) throws {
    source = try Source(file, capacity: Self.framesPerRender)
  }

  public func prepare(_ file: URL) throws {
    source = try Source(file, capacity: Self.framesPerRender)
  }

  public var isRunning: Bool {
    engine?.isRunning == true && configuredSource === source
  }

  public func configure(_ engine: AVAudioEngine) throws -> AVAudioFormat {
    let format = source.format
    let needsConnection = !engine.isInManualRenderingMode || engine.manualRenderingFormat != format
    if needsConnection {
      if engine.isInManualRenderingMode {
        engine.disconnectNodeOutput(engine.inputNode)
        engine.disableManualRenderingMode()
      }
      try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: Self.framesPerRender)
    }
    guard engine.inputNode.setManualRenderingInputPCMFormat(format, inputBlock: source.inputBlock) else {
      throw PlaybackError.inputConfigurationFailed
    }
    if needsConnection {
      try engine.connectNode(engine.inputNode, to: engine.mainMixerNode, format: format)
    }
    self.engine = engine
    configuredSource = source
    return format
  }

  public func play() async throws {
    guard let engine, isRunning else { throw PlaybackError.engineNotRunning }
    let source = source
    let frames = Self.framesPerRender
    let format = source.format
    guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else {
      throw PlaybackError.bufferAllocationFailed
    }
    let totalFrames = source.length + AVAudioFramePosition(format.sampleRate)
    let interval = Duration.seconds(Double(frames) / format.sampleRate / Self.speedWithoutDroppingTapBuffers)
    for _ in stride(from: 0, to: totalFrames, by: Int(frames)) {
      try Task.checkCancellation()
      guard engine.isRunning, configuredSource === source else { throw PlaybackError.engineNotRunning }
      let status = try engine.renderOffline(frames, to: output)
      try source.checkReadError()
      guard status == .success else { throw PlaybackError.renderFailed(status) }
      try await Task.sleep(for: interval)
    }
  }

  private enum PlaybackError: Error {
    case emptyFile(URL)
    case bufferAllocationFailed
    case inputConfigurationFailed
    case engineNotRunning
    case renderFailed(AVAudioEngineManualRenderingStatus)
  }

  private final class Source: Sendable {
    private struct Input {
      let file: AVAudioFile
      let buffer: AVAudioPCMBuffer
      var readError: (any Error)?
    }

    let format: AVAudioFormat
    let length: AVAudioFramePosition
    private let input: Mutex<Input>

    init(_ url: URL, capacity: AVAudioFrameCount) throws {
      let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
      format = file.processingFormat
      length = file.length
      guard length > 0 else { throw PlaybackError.emptyFile(url) }
      guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else {
        throw PlaybackError.bufferAllocationFailed
      }
      input = Mutex(Input(file: file, buffer: buffer))
    }

    var inputBlock: AVAudioIONodeInputBlock {
      { [self] frames in
        input.withLock { input in
          let buffer = input.buffer
          buffer.frameLength = 0
          do {
            if input.file.framePosition < length {
              try input.file.read(into: buffer, frameCount: frames)
            }
          } catch {
            input.readError = error
            return nil
          }
          let audioFrames = Int(buffer.frameLength)
          buffer.frameLength = frames
          if let channels = buffer.floatChannelData, audioFrames < Int(frames) {
            for channel in 0..<Int(format.channelCount) {
              channels[channel].advanced(by: audioFrames)
                .update(repeating: 0, count: Int(frames) - audioFrames)
            }
          }
          return UnsafePointer(buffer.audioBufferList)
        }
      }
    }

    func checkReadError() throws {
      if let error = input.withLock({ $0.readError }) { throw error }
    }
  }
}
