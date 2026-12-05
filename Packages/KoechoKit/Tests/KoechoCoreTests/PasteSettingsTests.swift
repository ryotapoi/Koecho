import Foundation
import Testing

@testable import KoechoCore

@MainActor
struct PasteSettingsTests {
  private func makeDefaults() -> UserDefaults {
    let suiteName = "test-\(UUID().uuidString)"
    return UserDefaults(suiteName: suiteName)!
  }

  @Test func defaultPasteDelay() {
    let settings = PasteSettings(defaults: makeDefaults())
    #expect(settings.pasteDelay == 2.0)
  }

  @Test func persistsPasteDelay() {
    let defaults = makeDefaults()

    let settings = PasteSettings(defaults: defaults)
    settings.pasteDelay = 5.0

    let reloaded = PasteSettings(defaults: defaults)
    #expect(reloaded.pasteDelay == 5.0)
  }

  @Test func clampsPasteDelayToZero() {
    let defaults = makeDefaults()
    let settings = PasteSettings(defaults: defaults)
    settings.pasteDelay = -1.0
    #expect(settings.pasteDelay == 0.0)

    let reloaded = PasteSettings(defaults: defaults)
    #expect(reloaded.pasteDelay == 0.0)
  }

  @Test func clampsNegativeValuesOnInit() {
    let defaults = makeDefaults()
    defaults.set(-3.0, forKey: "pasteDelay")

    let settings = PasteSettings(defaults: defaults)
    #expect(settings.pasteDelay == 0.0)
  }

  @Test func pinAtInputStartDefaultsOffForMissingAndInvalidValues() throws {
    let suiteName = "test-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let invalidValues: [Any?] = [nil, "true", 1, Data()]
    for value in invalidValues {
      defaults.set(value, forKey: "pinsApplicationAtInputStart")
      #expect(!PasteSettings(defaults: defaults).pinsApplicationAtInputStart)
    }
  }

  @Test func persistsPinAtInputStartInBothDirections() throws {
    let suiteName = "test-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let settings = PasteSettings(defaults: defaults)

    settings.pinsApplicationAtInputStart = true
    #expect(PasteSettings(defaults: defaults).pinsApplicationAtInputStart)
    settings.pinsApplicationAtInputStart = false
    #expect(!PasteSettings(defaults: defaults).pinsApplicationAtInputStart)
  }
}
