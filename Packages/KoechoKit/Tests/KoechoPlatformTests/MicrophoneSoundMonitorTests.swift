import AVFoundation
import Testing

@testable import KoechoPlatform

struct MicrophoneSoundMonitorTests {
  private let quietRoom: Float = 0.0005
  private let speech: Float = 0.03

  private func tone(
    _ amplitude: Float, seconds: Double, sampleRate: Double = 48_000, channels: AVAudioChannelCount = 1
  ) throws -> AVAudioPCMBuffer {
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: channels))
    let count = AVAudioFrameCount(sampleRate * seconds)
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count))
    buffer.frameLength = count
    let lastChannel = try #require(buffer.floatChannelData?[Int(channels) - 1])
    for channel in 0..<Int(channels) { buffer.floatChannelData?[channel].update(repeating: 0, count: Int(count)) }
    for index in 0..<Int(count) { lastChannel[index] = index.isMultiple(of: 2) ? amplitude : -amplitude }
    return buffer
  }

  private func hears(_ sounds: [(amplitude: Float, seconds: Double)]) throws -> [Bool] {
    let monitor = MicrophoneSoundMonitor(format: try tone(0, seconds: 0.1).format)
    return try sounds.map { try monitor.observe(tone($0.amplitude, seconds: $0.seconds)).hearsVoice }
  }

  @Test func silenceAndSteadyBackgroundAreNotVoice() throws {
    #expect(try hears([(0, 2)]) == [false])
    #expect(try hears(Array(repeating: (quietRoom, 0.1), count: 20)).allSatisfy { !$0 })
  }

  @Test func steadyBackgroundAfterTheMicrophoneStartsSilentIsNotVoice() throws {
    for startup in [0.1, 0.25, 1] {
      #expect(try hears([(0, startup)] + Array(repeating: (0.005, 0.1), count: 60)).allSatisfy { !$0 })
    }
  }

  @Test func voiceIsHeardOnceItLastsAndOnlyWhileItContinues() throws {
    let heard = try hears([
      (quietRoom, 1), (speech, 0.1), (speech, 0.1), (speech, 0.1), (speech, 0.1), (quietRoom, 0.1), (quietRoom, 1),
    ])
    #expect(heard == [false, false, false, true, true, false, false])
  }

  @Test func quietVoiceIsHeardAboveAQuietRoom() throws {
    #expect(try hears([(quietRoom, 1), (0.005, 0.5)]) == [false, true])
  }

  @Test func separateKeystrokesAreNotVoice() throws {
    let keystrokes = Array(repeating: [(Float(0.1), 0.02), (quietRoom, 0.28)], count: 10).flatMap { $0 }
    #expect(try hears([(quietRoom, 1)] + keystrokes).allSatisfy { !$0 })
  }

  @Test func smallBuffersAndAnyChannelCountTowardTheSameVoice() throws {
    let format = try tone(0, seconds: 0.1, sampleRate: 44_100, channels: 2).format
    let monitor = MicrophoneSoundMonitor(format: format)
    let heard = try (0..<50).map { _ in
      try monitor.observe(tone(0.1, seconds: 0.01, sampleRate: 44_100, channels: 2)).hearsVoice
    }
    #expect(!heard.prefix(29).contains(true))
    #expect(heard.contains(true))
  }

  @Test func firstSoundIsObservedOnce() throws {
    let monitor = MicrophoneSoundMonitor(format: try tone(0, seconds: 0.1).format)
    let sounds: [Float] = [0, quietRoom, quietRoom]
    #expect(try sounds.map { try monitor.observe(tone($0, seconds: 0.01)).isFirstSound } == [false, true, false])
  }
}
