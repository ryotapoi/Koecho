import Foundation
import KoechoCore
import KoechoPlatform

@MainActor
final class InputPanelLanguages {
  private var refreshOwner = AsyncOperationOwner()
  let manager: SpeechAnalyzerLocaleManager

  init(manager: SpeechAnalyzerLocaleManager = SpeechAnalyzerLocaleManager()) {
    self.manager = manager
  }

  var locales: [LocaleItem] { manager.reservedLocales }
  var hasMultipleLanguages: Bool { locales.count > 1 }

  func refresh(
    voiceInput: VoiceInputSettings,
    correctLanguage: @MainActor (String) async -> Void
  ) async {
    let token = refreshOwner.begin()
    let selection = voiceInput.speechAnalyzerLocale
    await manager.refreshReservations()
    guard refreshOwner.owns(token) else { return }
    refreshOwner.invalidate()
    guard !Task.isCancelled, voiceInput.speechAnalyzerLocale == selection else { return }

    await correctUnavailableSelection(selection, using: correctLanguage)
  }

  func correctUnavailableSelection(
    _ selection: String, using correctLanguage: @MainActor (String) async -> Void
  ) async {
    guard manager.findNormalizedMatch(for: selection, in: locales) == nil else { return }
    if let corrected = manager.correctSelection(currentSelection: selection, items: locales) {
      await correctLanguage(corrected)
    } else if selection == SpeechLocale.haasJapanese {
      await correctLanguage(manager.correctSelection(currentSelection: selection, items: manager.allLocales) ?? "ja-JP")
    }
  }

  static func displayCode(for identifier: String) -> String {
    if identifier == SpeechLocale.haasJapanese { return "Haas" }
    let code = identifier.replacingOccurrences(of: "_", with: "-")
    return code == "yue-CN" ? "yueCN" : code
  }
}
