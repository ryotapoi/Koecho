import CoreML
import Foundation
import HaasCoreML
import KoechoCore
import Observation

@MainActor @Observable
public final class HaasModelInstallation {
  public enum State: Equatable {
    case available
    case downloading(Double)
    case preparing
    case installed
    case failed(String)
  }

  static func temporary() -> HaasModelInstallation {
    HaasModelInstallation(directory: .temporaryDirectory.appending(path: "koecho-haas-\(UUID())"))
  }

  public convenience init(applicationSupportDirectory: URL) {
    self.init(directory: applicationSupportDirectory.appending(
      path: "Haas-ja-v1.5-int8-\(HaasModelDownload.revision)", directoryHint: .isDirectory))
  }

  public static var license: String {
    guard let url = Bundle.module.url(forResource: "Haas-LICENSE", withExtension: "txt"),
      let license = try? String(contentsOf: url, encoding: .utf8)
    else { return "" }
    return license
  }

  public private(set) var state: State
  let recognizer: HaasRecognizer
  private let directory: URL
  private let download: HaasModelDownload
  @ObservationIgnored private var installationOwner = AsyncOperationOwner()
  private var marker: URL { directory.appending(path: "ready") }
  private var compiledEncoder: URL { directory.appending(path: "encoder.mlmodelc") }

  public convenience init(directory: URL) {
    self.init(directory: directory, download: .int8)
  }

  init(directory: URL, download: HaasModelDownload) {
    self.directory = directory
    self.download = download
    recognizer = HaasRecognizer(directory: directory)
    let ready = FileManager.default.fileExists(atPath: directory.appending(path: "ready").path)
    state = ready && download.files.allSatisfy {
      $0.size(at: directory.appending(path: $0.path)) == $0.bytes
    } ? .installed : .available
  }

  public func install() async {
    switch state {
    case .available, .failed: break
    case .installed, .downloading, .preparing: return
    }
    let token = installationOwner.begin()
    state = .downloading(0)
    let result: State
    do {
      try await download.download(to: directory) { [weak self] progress in
        await self?.receivedDownloadProgress(progress, token: token)
      }
      installationOwner.applyIfCurrent(token) { state = .preparing }
      try await compileEncoder()
      try await recognizer.load()
      try Data().write(to: marker, options: .atomic)
      result = .installed
    } catch is CancellationError {
      result = .available
    } catch {
      try? FileManager.default.removeItem(at: compiledEncoder)
      result = .failed(error.localizedDescription)
    }
    installationOwner.applyIfCurrent(token) {
      installationOwner.invalidate()
      state = result
    }
  }

  public func remove() async throws {
    guard state == .installed else { return }
    try FileManager.default.removeItem(at: directory)
    state = .available
    await recognizer.unload()
  }

  private func receivedDownloadProgress(_ progress: Double, token: AsyncOperationToken) {
    installationOwner.applyIfCurrent(token) { state = .downloading(progress) }
  }

  private func compileEncoder() async throws {
    guard !FileManager.default.fileExists(atPath: compiledEncoder.path) else { return }
    let temporary = try await MLModel.compileModel(at: directory.appending(path: "encoder.mlpackage"))
    try FileManager.default.moveItem(at: temporary, to: compiledEncoder)
  }
}

extension HaasError: @retroactive LocalizedError {
  public var errorDescription: String? { description }
}
