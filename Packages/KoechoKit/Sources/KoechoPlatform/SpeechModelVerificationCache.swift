/// Session-scoped cache of locales whose SpeechAnalyzer model has been
/// verified as installed. Keys are `SpeechLocale.normalizationKey` values.
///
/// The shared instance is used because both `SpeechAnalyzerEngine` and the
/// throwaway `SpeechAnalyzerLocaleManager` instances consult it. The cache
/// avoids repeated model checks after `assetInstallationRequest` has verified
/// the locale, because released models can still appear in `installedLocales`
/// while requiring a fresh reservation/download before use.
/// macOS 26 observations also showed that reboot or disk pressure can remove model files;
/// a verification from a previous app session must not be persisted as availability.
@MainActor
final class SpeechModelVerificationCache {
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
