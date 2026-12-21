import AppKit
import Foundation
import KoechoCore
import Observation
import SwiftUI
import Testing

@testable import Koecho
@testable import KoechoPlatform

@MainActor
@Suite(.failOnUnexpectedAppInput)
struct InputPanelLanguagesTests {
  enum SettingsCancellation: CaseIterable {
    case finishesBeforeStartup
    case finishesAfterStartup
    case afterPublishingReservations
  }

  @Test(arguments: SettingsCancellation.allCases)
  func startupCorrectsSelectionWhenSettingsLoadIsCancelled(_ order: SettingsCancellation)
    async throws
  {
    let suiteName = "startup-locales-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let appState = AppState(settings: KoechoCore.Settings(defaults: defaults))
    let voiceInput = appState.settings.voiceInput
    voiceInput.speechAnalyzerLocale = "fr-FR"

    let (reads, arrivals) = AsyncStream<CheckedContinuation<[Locale], Never>>.makeStream()
    var requests = reads.makeAsyncIterator()
    let (supportedReads, supportedArrivals) =
      AsyncStream<CheckedContinuation<Void, Never>>.makeStream()
    var supportedRequests = supportedReads.makeAsyncIterator()
    let languages = fixture(supported: {
      if order == .afterPublishingReservations {
        await withCheckedContinuation { supportedArrivals.yield($0) }
      }
      return ["ja-JP", "en-US", "fr-FR"].map(Locale.init(identifier:))
    }) {
      await withCheckedContinuation { arrivals.yield($0) }
    }
    let section = VoiceInputSection(
      appState: appState,
      onChangeRecognition: { _ in Issue.record("Cancelled Settings changed recognition") },
      languages: languages
    )
    let picker = section.languageSection
    let startup = Task {
      await KoechoApp.loadRecognitionLanguagesOnStartup(appState: appState, languages: languages) {
        nil
      }
    }
    let startupRead = try #require(await requests.next())
    let settings = Task { await picker.loadLanguages() }
    let settingsRead = try #require(await requests.next())

    let reserved = ["ja-JP", "en-US"].map(Locale.init(identifier:))
    let cancelledReservations = reserved + [Locale(identifier: "fr-FR")]
    let expectedReservations: [Locale]
    let expectedSelection: String
    switch order {
    case .finishesBeforeStartup:
      settings.cancel()
      settingsRead.resume(returning: cancelledReservations)
      await settings.value
      startupRead.resume(returning: reserved)
      await startup.value
      expectedReservations = reserved
      expectedSelection = "ja-JP"
    case .finishesAfterStartup:
      settings.cancel()
      startupRead.resume(returning: reserved)
      await startup.value
      settingsRead.resume(returning: cancelledReservations)
      await settings.value
      expectedReservations = reserved
      expectedSelection = "ja-JP"
    case .afterPublishingReservations:
      let supportedRead = try #require(await supportedRequests.next())
      let (publications, published) = AsyncStream<Void>.makeStream()
      var nextPublication = publications.makeAsyncIterator()
      withObservationTracking {
        _ = languages.locales
      } onChange: {
        published.yield(())
        published.finish()
      }
      let newerReservations = [Locale(identifier: "en-US")]
      settingsRead.resume(returning: newerReservations)
      _ = await nextPublication.next()
      #expect(keys(languages.locales) == keys(newerReservations))
      settings.cancel()
      supportedRead.resume()
      await settings.value
      startupRead.resume(returning: reserved)
      await startup.value
      expectedReservations = newerReservations
      expectedSelection = "en-US"
    }
    arrivals.finish()
    supportedArrivals.finish()

    #expect(keys(languages.locales) == keys(expectedReservations))
    #expect(voiceInput.speechAnalyzerLocale == expectedSelection)
    #expect(VoiceInputSettings(defaults: defaults).speechAnalyzerLocale == expectedSelection)
  }

  @Test func olderRefreshCannotOverwriteNewerCandidatesOrSelection() async throws {
    let suiteName = "downloaded-locales-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let voiceInput = VoiceInputSettings(defaults: defaults)
    voiceInput.speechAnalyzerLocale = "ja-JP"
    let olderItems = [Locale(identifier: "ja-JP")]
    let newerItems = ["ja-JP", "en_US"].map(Locale.init(identifier:))
    var corrections: [String] = []
    let correctLanguage: @MainActor (String) async -> Void = {
      corrections.append($0)
      voiceInput.speechAnalyzerLocale = $0
    }

    let (started, starts) = AsyncStream<Void>.makeStream()
    var olderResult: CheckedContinuation<[Locale], Never>?
    var isFirstRead = true
    let languages = fixture {
      if isFirstRead {
        isFirstRead = false
        return await withCheckedContinuation {
          olderResult = $0
          starts.yield(())
          starts.finish()
        }
      }
      return newerItems
    }
    let olderRefresh = Task {
      await languages.refresh(voiceInput: voiceInput, correctLanguage: correctLanguage)
    }
    for await _ in started { break }

    voiceInput.speechAnalyzerLocale = "en-US"
    await languages.refresh(voiceInput: voiceInput, correctLanguage: correctLanguage)
    #expect(keys(languages.locales) == keys(newerItems))
    olderResult?.resume(returning: olderItems)
    await olderRefresh.value

    #expect(keys(languages.locales) == keys(newerItems))
    #expect(voiceInput.speechAnalyzerLocale == "en-US")
    #expect(corrections.isEmpty)
  }

  @Test func newerRefreshAloneCorrectsTheSameUnavailableSelection() async throws {
    let suiteName = "downloaded-locales-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let voiceInput = VoiceInputSettings(defaults: defaults)
    voiceInput.speechAnalyzerLocale = "fr-FR"

    let (reads, arrivals) = AsyncStream<CheckedContinuation<[Locale], Never>>.makeStream()
    var requests = reads.makeAsyncIterator()
    let languages = fixture {
      await withCheckedContinuation { arrivals.yield($0) }
    }
    var olderCorrections: [String] = []
    var newerCorrections: [String] = []
    let olderRefresh = Task {
      await languages.refresh(voiceInput: voiceInput) { olderCorrections.append($0) }
    }
    let olderRead = try #require(await requests.next())
    let newerRefresh = Task {
      await languages.refresh(voiceInput: voiceInput) { newerCorrections.append($0) }
    }
    let newerRead = try #require(await requests.next())

    let newerItems = [Locale(identifier: "en-US")]
    newerRead.resume(returning: newerItems)
    await newerRefresh.value
    olderRead.resume(returning: [Locale(identifier: "ja-JP")])
    await olderRefresh.value
    arrivals.finish()

    #expect(keys(languages.locales) == keys(newerItems))
    #expect(olderCorrections.isEmpty)
    #expect(newerCorrections == ["en-US"])
  }

  @Test func latestRefreshPublishesCandidatesWithoutCorrectingAChangedSelection() async throws {
    let suiteName = "downloaded-locales-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let voiceInput = VoiceInputSettings(defaults: defaults)
    voiceInput.speechAnalyzerLocale = "ja-JP"
    let items = [Locale(identifier: "ja-JP")]
    let languages = fixture {
      voiceInput.speechAnalyzerLocale = "en-US"
      return items
    }

    await languages.refresh(voiceInput: voiceInput) {
      Issue.record("Unexpected recognition correction to \($0)")
    }

    #expect(keys(languages.locales) == keys(items))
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
    let items = identifiers.map(Locale.init(identifier:))
    let languages = fixture { items }
    var corrections: [String] = []

    await languages.refresh(voiceInput: voiceInput) {
      corrections.append($0)
      voiceInput.speechAnalyzerLocale = $0
    }

    #expect(keys(languages.locales) == keys(items))
    #expect(corrections == correction.map { [$0] } ?? [])
    #expect(voiceInput.speechAnalyzerLocale == (correction ?? "en-US"))
  }

  private func fixture(
    supported: @escaping @MainActor () async -> [Locale] = { [] },
    reserved: @escaping @MainActor () async -> [Locale]
  ) -> InputPanelLanguages {
    InputPanelLanguages(
      manager: SpeechAnalyzerLocaleManager(
        verificationCache: SpeechModelVerificationCache(),
        dependencies: .init(
          supportedLocales: supported,
          reservedLocales: reserved,
          installationRequest: { _ in nil }
        )
      )
    )
  }

  private func keys(_ items: [LocaleItem]) -> Set<String> {
    Set(items.map(\.normalizedKey))
  }

  private func keys(_ locales: [Locale]) -> Set<String> {
    Set(locales.map { SpeechLocale.normalizationKey($0) })
  }
}

extension InputPanelLanguagesTests {
  enum Entry: String, CaseIterable {
    case initial, openSettings, selectLanguage, disableVoice, enableVoice
    case download, release, releaseSelected, prepare, prepareCached
  }

  @Test
  func languageManagementRejectsDuplicateRelease() async throws {
    let locale = Locale(identifier: "en-US")
    var reservations = [locale]
    var releaseRequests: [Locale] = []
    let finishRelease = AsyncStream<Void>.makeStream()
    defer { finishRelease.continuation.finish() }
    let manager = SpeechAnalyzerLocaleManager(
      verificationCache: SpeechModelVerificationCache(),
      dependencies: .init(
        supportedLocales: { [locale] },
        reservedLocales: { reservations },
        release: { requested in
          releaseRequests.append(requested)
          if releaseRequests.count == 1 {
            for await _ in finishRelease.stream {}
          }
          reservations.removeAll()
          return true
        },
        installationRequest: { _ in nil }
      )
    )
    _ = await manager.loadLocales(currentSelection: locale.identifier)
    let languages = InputPanelLanguages(manager: manager)
    try await withLanguageButton(
      "Release", identifier: locale.identifier, selection: .constant(locale.identifier),
      languages: languages
    ) { button in
      try #require(button.accessibilityPerformPress?() == true)
      try #require(button.accessibilityPerformPress?() == true)
      try await waitForLanguageOperation { !releaseRequests.isEmpty }
      finishRelease.continuation.finish()
      try await waitForLanguageOperation { languages.locales.isEmpty }
      #expect(releaseRequests == [locale])
    }
  }

  @Test(arguments: Entry.allCases)
  func recognitionLanguageDisplaysFollowEntry(_ entry: Entry) async throws {
    let japanese = "ja-JP"
    let english = "en-US"
    let french = "fr-FR"
    let supported = [japanese, english, french]
    let startsEnabled = entry != .enableVoice
    let preparesModel = entry == .prepare || entry == .prepareCached
    var reserved = preparesModel ? [] : [japanese, english]
    let cache = SpeechModelVerificationCache()
    var installationRequests: [String] = []
    let manager = SpeechAnalyzerLocaleManager(
      verificationCache: cache,
      dependencies: .init(
        supportedLocales: { supported.map(Locale.init(identifier:)) },
        reservedLocales: { reserved.map(Locale.init(identifier:)) },
        release: { locale in
          reserved.removeAll {
            SpeechLocale.normalizationKey($0) == SpeechLocale.normalizationKey(locale)
          }
          return true
        },
        installationRequest: { locale in
          let identifier = locale.identifier
          installationRequests.append(identifier)
          if preparesModel { throw URLError(.notConnectedToInternet) }
          return { reserved.append(identifier) }
        }
      )
    )
    let languages = InputPanelLanguages(manager: manager)
    let suiteName = "recognition-language-displays-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let appState = AppState(settings: KoechoCore.Settings(defaults: defaults))
    let settings = appState.settings.voiceInput
    var recognizedLocale: String?
    settings.isVoiceInputEnabled = startsEnabled
    settings.speechAnalyzerLocale = entry == .releaseSelected ? english : japanese
    var engineRequests: [String] = []
    let ctx = makeController(
      appState: appState, languages: languages,
      makeRecognitionEngine: { locale, deviceUID, onModelPrepared in
        recognizedLocale = locale.identifier
        guard preparesModel else { return MockVoiceInputEngine() }
        var dependencies = SpeechAnalyzerEngine.Dependencies()
        dependencies.permissionAction = { .proceed }
        dependencies.installationRequest = { _ in
          engineRequests.append(locale.identifier)
          return { reserved.append(japanese) }
        }
        dependencies.audioInput = { _, _ in throw VoiceInputEngineError.noAudioInputDevice }
        return SpeechAnalyzerEngine(
          locale: locale, deviceUID: deviceUID, verificationCache: cache,
          audioInputExclusiveAccess: AudioInputExclusiveAccess(),
          dependencies: dependencies, onModelPrepared: onModelPrepared)
      }
    )

    let finished = AsyncStream<Void>.makeStream()
    var completions = finished.stream.makeAsyncIterator()
    defer {
      finished.continuation.finish()
      ctx.controller.cancel()
    }

    let menu = MenuBarContent(
      appState: ctx.appState, historyStore: ctx.historyStore, languages: languages,
      onOpenPanel: {}, onCancelInput: {}, onSwitchLanguage: { _ in }, onQuit: {})
    let section = VoiceInputSection(
      appState: ctx.appState,
      onChangeRecognition: { change in
        await KoechoApp.changeRecognition(
          change, appState: appState, panelController: ctx.controller, languages: languages)
        finished.continuation.yield(())
      },
      languages: languages
    )
    let picker = section.languageSection

    #expect(keys(menu.recognitionLanguageMenu.locales).isEmpty)
    await KoechoApp.loadRecognitionLanguagesOnStartup(appState: appState, languages: languages) {
      nil
    }
    #expect(installationRequests.isEmpty)
    if preparesModel {
      await picker.loadLanguages()
      #expect(picker.pickerLocales.isEmpty)
      #expect(installationRequests == [japanese])
      reserved.append(english)
      if entry == .prepareCached {
        reserved.append(japanese)
        cache.markVerified(
          localeKey: SpeechLocale.normalizationKey(japanese), after: cache.releaseRevision)
      }
    }
    ctx.controller.showPanel()
    let panel = try #require(ctx.controller.panel.contentView as? NSHostingView<InputPanelContent>)

    var expected = Set(reserved.map { SpeechLocale.normalizationKey($0) })
    var selection = japanese
    if entry != .initial, !preparesModel {
      cache.markVerified(
        localeKey: SpeechLocale.normalizationKey(settings.speechAnalyzerLocale),
        after: cache.releaseRevision)
      await picker.loadLanguages()
    }
    switch entry {
    case .initial, .openSettings:
      break
    case .selectLanguage:
      picker.pickerSelection.wrappedValue = english
      _ = await completions.next()
      selection = english
      #expect(recognizedLocale == english)
    case .disableVoice:
      reserved.append(french)
      expected.insert(SpeechLocale.normalizationKey(french))
      section.voiceInputEnabled.wrappedValue = false
      _ = await completions.next()
      #expect(!settings.isVoiceInputEnabled)
      #expect(menu.recognitionLanguageMenu.isVisible)
      #expect(keys(menu.recognitionLanguageMenu.locales) == expected)
      #expect(
        keys(panel.rootView.toolbar(availableWidth: 480).recognitionLanguageMenu.locales)
          == expected)
      #expect(keys(picker.pickerLocales) == expected)
      await panel.rootView.onSwitchEngine()
    case .enableVoice:
      reserved.append(french)
      expected.insert(SpeechLocale.normalizationKey(french))
      await panel.rootView.onSwitchEngine()
      #expect(recognizedLocale == japanese)
    case .download:
      expected.insert(SpeechLocale.normalizationKey(french))
      try await operateLanguage(
        "Download", identifier: french, selection: section.speechAnalyzerLocale,
        languages: languages, expected: expected)
    case .release, .releaseSelected:
      expected.remove(SpeechLocale.normalizationKey(english))
      try await operateLanguage(
        "Release", identifier: english, selection: section.speechAnalyzerLocale,
        languages: languages, expected: expected)
      if entry == .releaseSelected {
        _ = await completions.next()
        #expect(recognizedLocale == japanese)
      }
    case .prepare, .prepareCached:
      expected = [SpeechLocale.normalizationKey(japanese), SpeechLocale.normalizationKey(english)]
      let engine = try #require(ctx.controller.voiceCoordinator.engine as? SpeechAnalyzerEngine)
      await engine.startTask?.value
      let deadline = ContinuousClock.now + .seconds(2)
      while keys(menu.recognitionLanguageMenu.locales) != expected, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(10))
      }
      #expect(engineRequests == (entry == .prepare ? [japanese] : []))
      #expect(cache.isVerified(localeKey: SpeechLocale.normalizationKey(japanese)))
      #expect(keys(menu.recognitionLanguageMenu.locales) == expected)
      #expect(
        keys(panel.rootView.toolbar(availableWidth: 480).recognitionLanguageMenu.locales)
          == expected)
      #expect(installationRequests == [japanese])
    }

    let toolbar = panel.rootView.toolbar(availableWidth: 480)
    for projection in [menu.recognitionLanguageMenu, toolbar.recognitionLanguageMenu] {
      #expect(keys(projection.locales) == expected)
      #expect(projection.isVisible == (expected.count > 1))
      let selected = projection.locales.filter { projection.selection(for: $0).wrappedValue }
      #expect(keys(selected) == [SpeechLocale.normalizationKey(selection)])
    }
    #expect(keys(picker.pickerLocales) == (entry == .initial ? [] : expected))
    #expect(picker.pickerSelection.wrappedValue == selection)
    if entry != .initial {
      #expect(keys(manager.allLocales.filter(\.isReserved)) == expected)
    }
  }

  private func operateLanguage(
    _ action: String, identifier: String, selection: Binding<String>,
    languages: InputPanelLanguages,
    expected: Set<String>
  ) async throws {
    try await withLanguageButton(
      action, identifier: identifier, selection: selection, languages: languages
    ) { button in
      try #require(button.accessibilityPerformPress?() == true)
      try await waitForLanguageOperation { keys(languages.locales) == expected }
    }
  }

  private func withLanguageButton(
    _ action: String, identifier: String, selection: Binding<String>,
    languages: InputPanelLanguages,
    operation: (AnyObject) async throws -> Void
  ) async throws {
    let host = NSHostingView(
      rootView: LanguageManagementSheet(selection: selection, languages: languages)
        .environment(\.accessibilityEnabled, true)
        .environment(\.locale, Locale(identifier: "en_US"))
    )
    let window = TestWindow(contentViewController: NSViewController())
    window.contentView = host
    window.setContentSize(NSSize(width: 520, height: 400))
    window.orderFront(nil)
    expectVisibleWithoutTakingFocus(window)
    defer {
      window.contentView = nil
      window.close()
    }
    host.layoutSubtreeIfNeeded()
    let button = try #require(languageButton(action, identifier: identifier, in: host))
    try await operation(button)
  }

  private func waitForLanguageOperation(_ completed: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(2)
    while !completed(), ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    try #require(completed())
  }

  private func languageButton(
    _ action: String, identifier: String, in view: NSView
  ) -> AnyObject? {
    let children = view.accessibilityChildren() ?? []
    let elements = children.map { $0 as AnyObject }
    if elements.contains(where: { accessibilityText($0) == identifier }),
      let button = elements.first(where: {
        $0.accessibilityRole?() == .button && $0.accessibilityLabel?() == action
      })
    {
      return button
    }
    for subview in view.subviews {
      if let button = languageButton(action, identifier: identifier, in: subview) {
        return button
      }
    }
    return nil
  }

  private func accessibilityText(_ element: AnyObject) -> String? {
    guard element.accessibilityRole?() == .staticText else {
      return nil
    }
    return element.perform(#selector(NSAccessibilityProtocol.accessibilityValue))?
      .takeUnretainedValue() as? String
  }
}
