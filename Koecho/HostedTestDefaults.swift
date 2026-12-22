import Darwin
import Foundation

nonisolated final class HostedTestDefaults: @unchecked Sendable {
  struct Record: Codable {
    let version: Int
    let launchID: String
    let pid: Int32
    let started: String
    let command: String
    let runID: String?
  }

  static let launch: HostedTestDefaults = {
    do {
      let environment = ProcessInfo.processInfo.environment
      let directory = environment["KOECHO_HOSTED_DEFAULTS_DIRECTORY"].map {
        URL(fileURLWithPath: $0, isDirectory: true)
      } ?? FileManager.default.temporaryDirectory.appendingPathComponent("koecho-hosted-defaults")
      return try HostedTestDefaults(directory: directory, runID: environment["KOECHO_HOSTED_DEFAULTS_RUN"])
    } catch {
      fatalError("Cannot record hosted test defaults ownership: \(error)")
    }
  }()

  let defaults: UserDefaults
  let recordURL: URL
  let record: Record

  init(directory: URL, runID: String? = nil) throws {
    let launchID = UUID().uuidString
    let process = Process()
    let pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: "/bin/ps")
    process.arguments = ["-p", String(getpid()), "-o", "lstart=", "-o", "command="]
    var environment = ProcessInfo.processInfo.environment
    environment["LC_ALL"] = "C.UTF-8"
    process.environment = environment
    process.standardOutput = pipe
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    let output = String(decoding: data, as: UTF8.self)
    let line = output.last == "\n" ? output.dropLast() : output[...]
    let fields = line.split(maxSplits: 5, whereSeparator: \.isWhitespace)
    guard process.terminationStatus == 0, fields.count == 6 else {
      throw CocoaError(.fileReadUnknown)
    }
    record = Record(
      version: 1, launchID: launchID, pid: getpid(),
      started: fields.prefix(5).joined(separator: " "),
      command: String(fields[5].drop(while: \.isWhitespace)),
      runID: runID)
    recordURL = directory.appendingPathComponent("\(launchID).json")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try JSONEncoder().encode(record).write(to: recordURL, options: .atomic)
    defaults = UserDefaults(suiteName: directory.appendingPathComponent(launchID).path)!
  }
}
