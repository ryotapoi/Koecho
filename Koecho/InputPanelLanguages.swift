import Foundation
import KoechoCore
import KoechoPlatform
import Observation

@MainActor @Observable
final class InputPanelLanguages {
  @ObservationIgnored private var latestRefreshID: UUID?
  var locales: [LocaleItem] = []

  var hasMultipleLanguages: Bool { locales.count > 1 }

  func refresh(
    voiceInput: VoiceInputSettings,
    loadLocales: () async -> [LocaleItem] = {
      await SpeechAnalyzerLocaleManager().refreshMenuLocales()
    },
    correctLanguage: @MainActor (String) async -> Void
  ) async {
    let refreshID = UUID()
    latestRefreshID = refreshID
    let selectionAtStart = voiceInput.speechAnalyzerLocale
    let items = await loadLocales()
    guard latestRefreshID == refreshID else { return }
    locales = items

    guard voiceInput.speechAnalyzerLocale == selectionAtStart else { return }

    // Preserve the Settings Picker tag when AssetInventory uses an equivalent identifier.
    let manager = SpeechAnalyzerLocaleManager()
    if manager.findNormalizedMatch(for: selectionAtStart, in: items) == nil,
      let corrected = manager.correctSelection(currentSelection: selectionAtStart, items: items)
    {
      await correctLanguage(corrected)
    }
  }

  static func displayCode(for identifier: String) -> String {
    let code = identifier.replacingOccurrences(of: "_", with: "-")
    // Cantonese is the only supported code longer than five characters.
    return code == "yue-CN" ? "yueCN" : code
  }
}
