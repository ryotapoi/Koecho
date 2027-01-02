import AVFoundation
import os

final class MicrophoneSoundMonitor: Sendable {
  struct Observation: Equatable {
    var isFirstSound = false
    var hearsVoice = false
  }

  private struct State {
    var hasReceivedSound = false
    var voice: SustainedVoiceDetector
  }

  private let state: OSAllocatedUnfairLock<State>

  init(format: AVAudioFormat) {
    state = OSAllocatedUnfairLock(
      initialState: State(voice: SustainedVoiceDetector(sampleRate: format.sampleRate)))
  }

  func observe(_ buffer: AVAudioPCMBuffer) -> Observation {
    guard let channels = buffer.floatChannelData else { return Observation() }
    let powers = (0..<Int(buffer.frameLength)).map { frame in
      (0..<Int(buffer.format.channelCount)).reduce(Float(0)) { loudest, channel in
        let sample = channels[channel][frame * buffer.stride]
        return max(loudest, sample * sample)
      }
    }
    return state.withLock { state in
      let isFirstSound = !state.hasReceivedSound && powers.contains { $0 > 0 }
      if isFirstSound { state.hasReceivedSound = true }
      let powersSinceFirstSound = isFirstSound ? powers.drop { $0 == 0 } : state.hasReceivedSound ? powers[...] : []
      return Observation(isFirstSound: isFirstSound, hearsVoice: state.voice.receive(powers: powersSinceFirstSound))
    }
  }
}

struct SustainedVoiceDetector {
  private static let windowSeconds = 0.1
  private static let recentWindowCount = 4
  private static let loudWindowsForVoice = 3
  private static let backgroundWindowCount = 50
  private static let quietestVoiceDecibels: Float = -60
  private static let alwaysVoiceDecibels: Float = -38
  private static let decibelsAboveBackground: Float = 10

  private let windowLength: Int
  private var windowPower: Float = 0
  private var windowFilled = 0
  private var levels: [Float] = []
  private var recentLoudness: [Bool] = []

  init(sampleRate: Double) {
    windowLength = max(1, Int(sampleRate * Self.windowSeconds))
  }

  mutating func receive(powers: ArraySlice<Float>) -> Bool {
    var hearsVoice = false
    for power in powers {
      windowPower += power
      windowFilled += 1
      guard windowFilled == windowLength else { continue }
      hearsVoice = finishWindow()
    }
    return hearsVoice
  }

  private mutating func finishWindow() -> Bool {
    let level = 10 * log10(max(windowPower / Float(windowLength), 1e-14))
    windowPower = 0
    windowFilled = 0

    levels = (levels + [level]).suffix(Self.backgroundWindowCount)
    let background = levels.min() ?? level
    let threshold = min(
      max(background + Self.decibelsAboveBackground, Self.quietestVoiceDecibels), Self.alwaysVoiceDecibels)
    let isLoud = level >= threshold

    recentLoudness = (recentLoudness + [isLoud]).suffix(Self.recentWindowCount)
    return isLoud && recentLoudness.count(where: { $0 }) >= Self.loudWindowsForVoice
  }
}
