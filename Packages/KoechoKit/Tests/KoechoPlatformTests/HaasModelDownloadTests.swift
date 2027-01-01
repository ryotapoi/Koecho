import Foundation
import Testing

@testable import KoechoPlatform

struct HaasModelDownloadTests {
  @Test func resumesAnInterruptedFileAndChecksTheFinishedBytes() async throws {
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let target = directory.appending(path: "resume")
    try Data("ab".utf8).write(to: target)

    try await downloader(path: "resume").download(to: directory) { _ in }

    #expect(try Data(contentsOf: target) == Data("abc".utf8))
  }

  @Test func corruptedDownloadIsRemovedAndReported() async throws {
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }

    await #expect(throws: HaasDownloadError.damagedFile) {
      try await downloader(path: "damaged").download(to: directory) { _ in }
    }

    #expect(!FileManager.default.fileExists(atPath: directory.appending(path: "damaged").path))
  }

  @Test func notEnoughSpaceLeavesAnInterruptedDownloadIntact() async throws {
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let partial = directory.appending(path: "resume")
    try Data("a".utf8).write(to: partial)
    var configured = downloader(path: "resume")
    configured.availableSpace = { _ in 1 }
    let download = configured

    await #expect(throws: HaasDownloadError.lowStorage) {
      try await download.download(to: directory) { _ in }
    }

    #expect(try Data(contentsOf: partial) == Data("a".utf8))
  }

  private func makeDirectory() throws -> URL {
    let path = URL.temporaryDirectory.appending(path: "HaasModelDownloadTests-\(UUID())")
    try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
    return path
  }

  private func downloader(path: String) -> HaasModelDownload {
    HaasModelDownload(
      source: URL(string: "https://haas-download-test.invalid/")!,
      files: [
        HaasModelFile(
          path: path, bytes: 3,
          digest: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
      ],
      compilationSpace: 0,
      makeConfiguration: {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [HaasDownloadResponse.self]
        return config
      }
    )
  }
}

private final class HaasDownloadResponse: URLProtocol, @unchecked Sendable {
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    guard let url = request.url else { return }
    let isResume = url.lastPathComponent == "resume"
    let validRange = request.value(forHTTPHeaderField: "Range") == "bytes=2-"
    let status = isResume ? (validRange ? 206 : 416) : 200
    let response = HTTPURLResponse(
      url: url, statusCode: status, httpVersion: nil,
      headerFields: isResume ? ["Content-Range": "bytes 2-2/3"] : nil
    )!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data((isResume ? "c" : "bad").utf8))
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}
}
