import Foundation
import KoechoCore
import KoechoPlatform
import Testing

@testable import Koecho

@MainActor
struct InputPanelLanguagesTests {
  @Test func olderRefreshCannotOverwriteNewerCandidatesOrSelection() async throws {
    let suiteName = "downloaded-locales-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let voiceInput = VoiceInputSettings(defaults: defaults)
    voiceInput.speechAnalyzerLocale = "ja-JP"
    let languages = InputPanelLanguages()
    let olderItems = [locale("ja-JP")]
    let newerItems = [locale("ja-JP"), locale("en_US")]
    var corrections: [String] = []
    let correctLanguage: @MainActor (String) async -> Void = {
      corrections.append($0)
      voiceInput.speechAnalyzerLocale = $0
    }

    let (started, starts) = AsyncStream<Void>.makeStream()
    var olderResult: CheckedContinuation<[LocaleItem], Never>?
    let olderRefresh = Task {
      await languages.refresh(
        voiceInput: voiceInput,
        loadLocales: {
          await withCheckedContinuation {
            olderResult = $0
            starts.yield(())
            starts.finish()
          }
        }, correctLanguage: correctLanguage)
    }
    for await _ in started { break }

    voiceInput.speechAnalyzerLocale = "en-US"
    await languages.refresh(
      voiceInput: voiceInput, loadLocales: { newerItems },
      correctLanguage: correctLanguage)
    #expect(languages.locales == newerItems)
    olderResult?.resume(returning: olderItems)
    await olderRefresh.value

    #expect(languages.locales == newerItems)
    #expect(voiceInput.speechAnalyzerLocale == "en-US")
    #expect(corrections.isEmpty)
  }

  @Test func latestRefreshPublishesCandidatesWithoutCorrectingAChangedSelection() async throws {
    let suiteName = "downloaded-locales-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let voiceInput = VoiceInputSettings(defaults: defaults)
    voiceInput.speechAnalyzerLocale = "ja-JP"
    let languages = InputPanelLanguages()
    let items = [locale("ja-JP")]

    await languages.refresh(
      voiceInput: voiceInput,
      loadLocales: {
        voiceInput.speechAnalyzerLocale = "en-US"
        return items
      }
    ) {
      Issue.record("Unexpected recognition correction to \($0)")
    }

    #expect(languages.locales == items)
    #expect(voiceInput.speechAnalyzerLocale == "en-US")
  }

  @Test(arguments: [
    (["fr-FR", "ja-JP"], "ja-JP" as String?),
    (["fr-FR"], "fr-FR"),
    (["en_US"], nil),
    ([], nil),
  ])
  func latestRefreshUsesExistingFallbacks(_ identifiers: [String], _ correction: String?)
    async throws
  {
    let suiteName = "downloaded-locales-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let voiceInput = VoiceInputSettings(defaults: defaults)
    voiceInput.speechAnalyzerLocale = "en-US"
    let languages = InputPanelLanguages()
    let items = identifiers.map(locale)
    var corrections: [String] = []

    await languages.refresh(voiceInput: voiceInput, loadLocales: { items }) {
      corrections.append($0)
      voiceInput.speechAnalyzerLocale = $0
    }

    #expect(languages.locales == items)
    #expect(corrections == correction.map { [$0] } ?? [])
    #expect(voiceInput.speechAnalyzerLocale == (correction ?? "en-US"))
  }

  private func locale(_ identifier: String) -> LocaleItem {
    LocaleItem(
      identifier: identifier, displayName: identifier,
      normalizedKey: SpeechLocale.normalizationKey(identifier), isReserved: true)
  }
}
