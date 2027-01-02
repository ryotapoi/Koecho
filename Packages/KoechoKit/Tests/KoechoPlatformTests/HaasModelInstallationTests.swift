import Foundation
import HaasCoreML
import Testing

@testable import KoechoPlatform

@MainActor
struct HaasModelInstallationTests {
  @Test func modelFailureShowsItsOwnExplanation() {
    let failure: any Error = HaasError.loadFailed("cannot load encoder (16.0 GB of storage free)")
    #expect(failure.localizedDescription == "cannot load encoder (16.0 GB of storage free)")
  }

  @Test func failedPreparationRebuildsTheCompiledEncoderNextTime() async throws {
    let directory = URL.temporaryDirectory.appending(path: "HaasModelInstallationTests-\(UUID())")
    defer { try? FileManager.default.removeItem(at: directory) }
    let damagedEncoder = directory.appending(path: "encoder.mlmodelc")
    try FileManager.default.createDirectory(at: damagedEncoder, withIntermediateDirectories: true)
    let installation = HaasModelInstallation(
      directory: directory,
      download: HaasModelDownload(
        source: URL(string: "https://haas-download-test.invalid/")!, files: [], compilationSpace: 0))

    await installation.install()

    guard case .failed = installation.state else {
      Issue.record("Expected a failure, got \(installation.state)")
      return
    }
    #expect(!FileManager.default.fileExists(atPath: damagedEncoder.path))
  }
}
