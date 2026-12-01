import Foundation
import KoechoCore
import KoechoPlatform
import SwiftUI
import Testing

@testable import Koecho

@MainActor
struct InitialSpeechAnalyzerSelectionTests {
  @Test func pickerResolvesAnExternallySelectedLocaleAliasWithoutRewritingIt() {
    var storedIdentifier = "ja-JP"
    let selection = Binding(get: { storedIdentifier }, set: { storedIdentifier = $0 })
    let locales = ["ja-JP", "en-US"].map {
      LocaleItem(
        identifier: $0, displayName: $0, normalizedKey: SpeechLocale.normalizationKey($0),
        isReserved: true)
    }
    let pickerSelection = speechAnalyzerPickerSelection(selection, locales: locales)

    #expect(pickerSelection.wrappedValue == "ja-JP")

    selection.wrappedValue = "en_US"
    #expect(pickerSelection.wrappedValue == "en-US")
    #expect(selection.wrappedValue == "en_US")

    pickerSelection.wrappedValue = "ja-JP"
    #expect(selection.wrappedValue == "ja-JP")
  }

  @Test(arguments: ["en-US", String?.none])
  func unchangedSelectionAppliesOnlyCorrection(_ correction: String?) async throws {
    let suiteName = "initial-speech-selection-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    defaults.set("en_US", forKey: "speechAnalyzerLocale")
    let settings = VoiceInputSettings(defaults: defaults)
    let selection = Binding(
      get: { settings.speechAnalyzerLocale },
      set: { settings.speechAnalyzerLocale = $0 }
    )

    await updateSpeechAnalyzerSelection(selection: selection) { initialSelection in
      #expect(initialSelection == "en_US")
      return correction
    }

    #expect(selection.wrappedValue == (correction ?? "en_US"))
    #expect(VoiceInputSettings(defaults: defaults).speechAnalyzerLocale == selection.wrappedValue)
  }

  @Test(arguments: [false, true])
  func delayedCorrectionDoesNotOverwriteChangedOrCancelledSelection(
    cancel: Bool
  ) async throws {
    let suiteName = "delayed-speech-selection-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    defaults.set("en_US", forKey: "speechAnalyzerLocale")
    let settings = VoiceInputSettings(defaults: defaults)
    let selection = Binding(
      get: { settings.speechAnalyzerLocale },
      set: { settings.speechAnalyzerLocale = $0 }
    )
    var result: CheckedContinuation<String?, Never>?
    var loadTask: Task<Void, Never>?
    await withCheckedContinuation { started in
      loadTask = Task {
        await updateSpeechAnalyzerSelection(selection: selection) { currentSelection in
          #expect(currentSelection == "en_US")
          return await withCheckedContinuation { continuation in
            result = continuation
            started.resume()
          }
        }
      }
    }
    let task = try #require(loadTask)
    if cancel {
      task.cancel()
    } else {
      // This writes through the same Binding and persistence path as the Picker.
      selection.wrappedValue = "ja-JP"
    }
    let expected = cancel ? "en_US" : "ja-JP"
    result?.resume(returning: "en-US")
    await task.value

    #expect(selection.wrappedValue == expected)
    #expect(VoiceInputSettings(defaults: defaults).speechAnalyzerLocale == expected)
  }
}
