import KoechoCore
import KoechoPlatform
import SwiftUI

struct RecognitionLanguageMenu<Label: View>: View {
  let locales: [LocaleItem]
  let selectedLanguage: String
  let panelActions: InputPanelState.AvailableActions
  let onSelect: (String) -> Void
  let label: Label

  var body: some View {
    if isVisible {
      Menu {
        ForEach(locales) { locale in
          Toggle(isOn: selection(for: locale)) {
            Text(verbatim: locale.displayName)
          }
        }
      } label: {
        label
      }
      .disabled(panelActions.recognitionDisabled)
    }
  }

  var isVisible: Bool { locales.count > 1 }

  func selection(for locale: LocaleItem) -> Binding<Bool> {
    Binding(
      get: { locale.normalizedKey == SpeechLocale.normalizationKey(selectedLanguage) },
      set: { _ in onSelect(locale.identifier) }
    )
  }
}
