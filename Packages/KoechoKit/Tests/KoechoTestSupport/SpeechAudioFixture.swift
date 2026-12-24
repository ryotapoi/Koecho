import Foundation

public enum SpeechAudioFixture {
  case sightseeing
  case trainTrip

  public var words: [String] {
    switch self {
    case .sightseeing: ["京都", "桜", "見て", "神戸", "港", "歩き"]
    case .trainTrip: ["大阪", "電車", "乗り", "奈良", "公園", "行き"]
    }
  }

  private var sentence: String {
    switch self {
    case .sightseeing: "京都の桜を見て、神戸の港を歩きました。"
    case .trainTrip: "大阪で電車に乗り、奈良の公園へ行きました。"
    }
  }

  public func fileURL() throws -> URL {
    let files = FileManager.default
    let repository = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
    let directory = repository.appendingPathComponent(".tmp/speech-audio", isDirectory: true)
    let audio = directory.appendingPathComponent(sentence).appendingPathExtension("wav")
    if !files.fileExists(atPath: audio.path) {
      try files.createDirectory(at: directory, withIntermediateDirectories: true)
      let process = Process()
      process.executableURL = repository.appendingPathComponent("scripts/make-speech-audio.sh")
      process.arguments = [sentence, audio.path]
      try process.run()
      process.waitUntilExit()
      guard process.terminationStatus == 0 else {
        throw GenerationError(status: process.terminationStatus, output: audio)
      }
    }
    return audio
  }

  public func occursOnceInOrder(in text: String) -> Bool {
    var remaining = text[...]
    for word in words {
      guard let range = remaining.range(of: word), text.components(separatedBy: word).count == 2 else {
        return false
      }
      remaining = remaining[range.upperBound...]
    }
    return true
  }

  private struct GenerationError: Error {
    let status: Int32
    let output: URL
  }
}
