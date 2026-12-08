import KoechoCore
import Speech

@MainActor
enum SpeechModelPreparation {
  static func installationRequest(for transcriber: DictationTranscriber) async throws
    -> (() async throws -> Void)?
  {
    guard let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber])
    else { return nil }
    return { try await request.downloadAndInstall() }
  }

  static func ensureModelAvailable(
    localeKey: String,
    isVerified: (String) -> Bool,
    markVerified: (String) -> Void,
    installationRequest: () async throws -> (() async throws -> Void)?,
    updateStatus: (VoiceInputEngineStatus?) -> Void = { _ in }
  ) async throws {
    try Task.checkCancellation()
    guard !isVerified(localeKey) else { return }

    do {
      let downloadAndInstall = try await installationRequest()
      try Task.checkCancellation()
      if let downloadAndInstall {
        updateStatus(.downloadingModel)
        try Task.checkCancellation()
        try await downloadAndInstall()
        try Task.checkCancellation()
        updateStatus(nil)
      }
      try Task.checkCancellation()
      markVerified(localeKey)
    } catch {
      try Task.checkCancellation()
      updateStatus(nil)
      throw error
    }
  }
}
