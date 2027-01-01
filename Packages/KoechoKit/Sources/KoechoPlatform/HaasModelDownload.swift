import CryptoKit
import Foundation

struct HaasModelFile: Sendable {
  let path: String
  let bytes: Int64
  let digest: String

  func size(at url: URL) -> Int64 {
    let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
    return (attributes?[.size] as? NSNumber)?.int64Value ?? 0
  }

  func verify(at url: URL) throws -> Bool {
    guard size(at: url) == bytes else { return false }
    let file = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    if digest.count == 40 {
      var hash = Insecure.SHA1()
      hash.update(data: Data("blob \(bytes)\0".utf8))
      while let data = try file.read(upToCount: 1024 * 1024), !data.isEmpty {
        try Task.checkCancellation()
        hash.update(data: data)
      }
      return hex(hash.finalize()) == digest
    }
    var hash = SHA256()
    while let data = try file.read(upToCount: 1024 * 1024), !data.isEmpty {
      try Task.checkCancellation()
      hash.update(data: data)
    }
    return hex(hash.finalize()) == digest
  }

  private func hex(_ digest: some Sequence<UInt8>) -> String {
    digest.map { String(format: "%02x", $0) }.joined()
  }
}

enum HaasDownloadError: LocalizedError, Equatable {
  case lowStorage
  case invalidResponse
  case damagedFile

  var errorDescription: String? {
    switch self {
    case .lowStorage: String(localized: "There is not enough free disk space to install Haas.")
    case .invalidResponse: String(localized: "The Haas download server returned an unexpected response.")
    case .damagedFile: String(localized: "A Haas model file is damaged. Try downloading again.")
    }
  }
}

struct HaasModelDownload: Sendable {
  let source: URL
  let files: [HaasModelFile]
  let compilationSpace: Int64
  var makeConfiguration: @Sendable () -> URLSessionConfiguration = { .ephemeral }
  var availableSpace: @Sendable (URL) throws -> Int64? = {
    try $0.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
      .volumeAvailableCapacityForImportantUsage
  }

  @concurrent
  func download(to directory: URL, report: @escaping @Sendable (Double) async -> Void) async throws {
    let fs = FileManager.default
    try fs.createDirectory(at: directory, withIntermediateDirectories: true)
    let total = files.reduce(Int64(0)) { $0 + $1.bytes }
    let remaining = files.reduce(Int64(0)) {
      $0 + $1.bytes - min($1.bytes, $1.size(at: directory.appending(path: $1.path)))
    }
    try requireSpace(remaining + compilationSpace, at: directory)
    var completed: Int64 = 0
    for file in files {
      try Task.checkCancellation()
      let target = directory.appending(path: file.path)
      if try !file.verify(at: target) {
        try fs.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let size = file.size(at: target)
        if size >= file.bytes {
          try fs.removeItem(at: target)
        }
        let offset = file.size(at: target)
        try requireSpace(file.bytes - offset + compilationSpace, at: directory)
        if !fs.fileExists(atPath: target.path) {
          try Data().write(to: target)
        }
        let received = completed
        try await HaasFileTransfer.get(
          source.appending(path: file.path), to: target, offset: offset, length: file.bytes,
          configuration: makeConfiguration()
        ) { bytes in
          await report(Double(received + bytes) / Double(total))
        }
        guard try file.verify(at: target) else {
          try fs.removeItem(at: target)
          throw HaasDownloadError.damagedFile
        }
      }
      completed += file.bytes
      await report(Double(completed) / Double(total))
    }
  }

  private func requireSpace(_ bytes: Int64, at directory: URL) throws {
    if let capacity = try availableSpace(directory), capacity < bytes {
      throw HaasDownloadError.lowStorage
    }
  }
}

private final class HaasFileTransfer: NSObject, URLSessionDataDelegate, Sendable {
  private let file: FileHandle
  private let offset: Int64
  private let length: Int64
  private let events: AsyncThrowingStream<Int64, any Error>.Continuation

  init(
    file: FileHandle, offset: Int64, length: Int64,
    events: AsyncThrowingStream<Int64, any Error>.Continuation
  ) {
    self.file = file
    self.offset = offset
    self.length = length
    self.events = events
  }

  static func get(
    _ url: URL, to target: URL, offset: Int64, length: Int64,
    configuration: URLSessionConfiguration, report: @Sendable (Int64) async -> Void
  ) async throws {
    let file = try FileHandle(forWritingTo: target)
    let (stream, events) = AsyncThrowingStream<Int64, any Error>.makeStream(bufferingPolicy: .bufferingNewest(1))
    let delegate = HaasFileTransfer(file: file, offset: offset, length: length, events: events)
    configuration.urlCache = nil
    let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    var request = URLRequest(url: url)
    if offset > 0 { request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range") }
    let task = session.dataTask(with: request)
    task.resume()
    defer { session.finishTasksAndInvalidate() }
    try await withTaskCancellationHandler {
      for try await bytes in stream { await report(bytes) }
      try Task.checkCancellation()
    } onCancel: {
      task.cancel()
    }
  }

  func urlSession(
    _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
  ) {
    do {
      guard let http = response as? HTTPURLResponse else { throw HaasDownloadError.invalidResponse }
      switch http.statusCode {
      case 200:
        try file.truncate(atOffset: 0)
        try file.seek(toOffset: 0)
      case 206 where offset > 0:
        guard http.value(forHTTPHeaderField: "Content-Range") == "bytes \(offset)-\(length - 1)/\(length)"
        else { throw HaasDownloadError.invalidResponse }
        try file.seek(toOffset: UInt64(offset))
      default: throw HaasDownloadError.invalidResponse
      }
      completionHandler(.allow)
    } catch {
      events.finish(throwing: error)
      completionHandler(.cancel)
    }
  }

  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
    do {
      try file.write(contentsOf: data)
      let written = Int64(try file.offset())
      guard written <= length else { throw HaasDownloadError.damagedFile }
      events.yield(written)
    } catch {
      events.finish(throwing: error)
      dataTask.cancel()
    }
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
    try? file.close()
    events.finish(throwing: error)
  }
}

extension HaasModelDownload {
  static let revision = "d94a9ea278fe0b23d2e4fcc3c4d5e11d547ee061"
  static let int8 = HaasModelDownload(
    source: URL(string: "https://huggingface.co/third-intelligence/Haas-ja-v1.5-CoreML/resolve/\(revision)/Haas-ja-v1.5-int8/")!,
    files: [
      HaasModelFile(
        path: "config.json", bytes: 916,
        digest: "c895c2b7e8df1c76a36fad968f4b5fbe91de1b8e"),
      HaasModelFile(
        path: "decoder.bin", bytes: 25019004,
        digest: "204b6001f3b2e7b7bd0e1092f74b2ce65eac72ba6fb7016ea93a9c59aa74a02a"),
      HaasModelFile(
        path: "encoder.mlpackage/Data/com.apple.CoreML/model.mlmodel", bytes: 4522092,
        digest: "05536687edd6169dc6dc263e6e1ec9db129a6dc62a6e07a5e4c35a4f29c00c52"),
      HaasModelFile(
        path: "encoder.mlpackage/Data/com.apple.CoreML/weights/weight.bin", bytes: 635690510,
        digest: "b45ac06e13e2e069ece599b3d7843116289e23652cb005340ef5b84886963420"),
      HaasModelFile(
        path: "encoder.mlpackage/Manifest.json", bytes: 617,
        digest: "0d4ba8d41ce5ba7eae6b3f9c5c4c164b7494f210"),
      HaasModelFile(
        path: "mel_filterbank.f32", bytes: 131584,
        digest: "eb5cf9eb93b8038062ebc849b14ec85098abe1c915bc22262be8ad336bcf563a"),
      HaasModelFile(
        path: "mel_window.f32", bytes: 1600,
        digest: "a8d8172ffa08872772c28daae7960ceeab0e6a08"),
      HaasModelFile(
        path: "speaker.mlpackage/Data/com.apple.CoreML/model.mlmodel", bytes: 439541,
        digest: "a7dcf44e354f716258b2173b34988292e579df5144d865e7123b7ba75e202b00"),
      HaasModelFile(
        path: "speaker.mlpackage/Data/com.apple.CoreML/weights/weight.bin", bytes: 50800064,
        digest: "13a78a7d6f35498948a22c42b857093723566f12e0dbc90566a7abb5ec9c2fe8"),
      HaasModelFile(
        path: "speaker.mlpackage/Manifest.json", bytes: 617,
        digest: "3883cdbf6795ed64da37abd7cfc41b29b099a998"),
      HaasModelFile(
        path: "tokenizer.json", bytes: 405686,
        digest: "10054aabdd1e04ac2dac3785579b00f4a7ce5533"),
      HaasModelFile(
        path: "vocab.json", bytes: 23661,
        digest: "099e9e84cdb6981963a96d12198e277d8310e20e"),
    ],
    compilationSpace: 650_000_000
  )
}
