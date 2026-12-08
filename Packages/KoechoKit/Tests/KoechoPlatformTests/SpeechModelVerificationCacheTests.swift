import Foundation
import KoechoCore
import Testing

@testable import KoechoPlatform

@MainActor
struct SpeechModelVerificationCacheTests {
  @Test func markVerifiedStoresLocaleKeyForSession() {
    let cache = SpeechModelVerificationCache()
    let locale = Locale(identifier: "en-US")
    let key = SpeechLocale.normalizationKey(locale)

    #expect(!cache.isVerified(localeKey: key))

    cache.markVerified(localeKey: key, after: cache.releaseRevision)

    #expect(cache.isVerified(localeKey: key))
  }

  @Test func releaseInvalidatesOnlyTheMatchingLocale() {
    let cache = SpeechModelVerificationCache()
    let english = Locale(identifier: "en-US")
    let japanese = Locale(identifier: "ja-JP")
    let englishKey = SpeechLocale.normalizationKey(english)
    let japaneseKey = SpeechLocale.normalizationKey(japanese)

    cache.markVerified(localeKey: englishKey, after: cache.releaseRevision)
    cache.markVerified(localeKey: japaneseKey, after: cache.releaseRevision)

    cache.recordRelease(localeKey: englishKey)

    #expect(!cache.isVerified(localeKey: englishKey))
    #expect(cache.isVerified(localeKey: japaneseKey))
  }

  @Test func separateInstancesDoNotShareVerificationState() {
    let first = SpeechModelVerificationCache()
    let second = SpeechModelVerificationCache()
    let key = SpeechLocale.normalizationKey("en_US")

    first.markVerified(localeKey: key, after: first.releaseRevision)

    #expect(first.isVerified(localeKey: key))
    #expect(!second.isVerified(localeKey: key))
  }
}
