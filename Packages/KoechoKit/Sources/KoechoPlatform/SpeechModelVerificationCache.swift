@MainActor
final class SpeechModelVerificationCache {
  // Released models can still appear in installedLocales until re-reserved or downloaded.
  // Reboot or disk pressure can remove model files, so never persist this verification.
  static let shared = SpeechModelVerificationCache()

  private var verifiedLocaleKeys: Set<String> = []
  private var localeReleaseRevisions: [String: UInt64] = [:]
  private(set) var releaseRevision: UInt64 = 0

  func isVerified(localeKey: String) -> Bool {
    verifiedLocaleKeys.contains(localeKey)
  }

  func markVerified(localeKey: String, after revision: UInt64) {
    guard !wasReleased(localeKey: localeKey, after: revision) else { return }
    verifiedLocaleKeys.insert(localeKey)
  }

  func wasReleased(localeKey: String, after revision: UInt64) -> Bool {
    localeReleaseRevisions[localeKey, default: 0] > revision
  }

  func recordRelease(localeKey: String) {
    releaseRevision += 1
    localeReleaseRevisions[localeKey] = releaseRevision
    verifiedLocaleKeys.remove(localeKey)
  }
}
