import AppKit
import Foundation
import KoechoCore
import KoechoPlatform
import SwiftUI
import Testing
import XCTest

@testable import Koecho

@MainActor
@Suite(.failOnUnexpectedAppInput)
struct MenuBarContentTests {
  @Test func unifiedCopyPrefersTransientContentAndFallsBackToCurrentHistory() {
    let appState = makeTestAppState()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let history = HistoryStore(directoryURL: directory)
    let menu = MenuBarContent(
      appState: appState, historyStore: history, languages: testInputPanelLanguages(),
      onOpenPanel: {}, onCancelInput: {}, onSwitchLanguage: { _ in }, onQuit: {})
    let pasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }
    pasteboard.setString("untouched", forType: .string)
    #expect(menu.contentToCopy == nil)
    #expect(!menu.copyLastContentToClipboard(using: pasteboard))
    #expect(pasteboard.string(forType: .string) == "untouched")

    history.add(text: "history", settings: appState.settings.history)
    #expect(menu.contentToCopy == "history")
    #expect(menu.copyLastContentToClipboard(using: pasteboard))
    #expect(pasteboard.string(forType: .string) == "history")
    #expect(appState.lastContent == nil)
    history.add(text: "new history", settings: appState.settings.history)
    #expect(menu.contentToCopy == "new history")
    #expect(history.clear())
    #expect(menu.contentToCopy == nil)

    history.add(text: "history", settings: appState.settings.history)
    appState.retainLastContent(" cancelled\n")
    for _ in 0..<2 {
      #expect(menu.contentToCopy == " cancelled\n")
      #expect(menu.copyLastContentToClipboard(using: pasteboard))
      #expect(pasteboard.string(forType: .string) == " cancelled\n")
    }
    #expect(history.clear())
    #expect(menu.contentToCopy == " cancelled\n")
    #expect(appState.lastContent == " cancelled\n")
  }

  @Test(arguments: [false, true], [0, 1, 2])
  func recognitionLanguageMenuVisibilityFollowsLocaleCount(voiceEnabled: Bool, localeCount: Int) {
    withLanguageMenus(voiceEnabled: voiceEnabled, localeCount: localeCount) { menuBar, toolbar, _ in
      #expect(menuBar.recognitionLanguageMenu.isVisible == (localeCount == 2))
      #expect(toolbar.recognitionLanguageMenu.isVisible == (localeCount == 2))
    }
  }

  @Test
  func recognitionLanguageMenusShowOrderedNamesAndNormalizedSelection() {
    withLanguageMenus { menuBar, toolbar, _ in
      for menu in [menuBar.recognitionLanguageMenu, toolbar.recognitionLanguageMenu] {
        #expect(menu.locales.map(\.displayName) == ["Japanese", "English (US)"])
        #expect(menu.locales.map { menu.selection(for: $0).wrappedValue } == [false, true])
      }
    }
  }

  @Test func recognitionLanguageMenuAvailabilityFollowsPanelActions() {
    withLanguageMenus { menuBar, toolbar, appState in
      #expect(!menuBar.recognitionLanguageMenu.panelActions.recognitionDisabled)
      #expect(!toolbar.recognitionLanguageMenu.panelActions.recognitionDisabled)

      appState.advanceInputPanel(.openWithHotkey(UUID()))
      beginTestConfirmation(in: appState)
      let busyToolbar = makeToolbar(
        appState: appState, languages: toolbar.languages, onSelect: { _ in })
      #expect(menuBar.recognitionLanguageMenu.panelActions.recognitionDisabled)
      #expect(busyToolbar.recognitionLanguageMenu.panelActions.recognitionDisabled)
    }
  }

  @Test func recognitionLanguageMenusSelectWhileVoiceIsOff() async throws {
    var menuBarSelections: [String] = []
    var toolbarSelections: [String] = []
    let selections = XCTestExpectation(description: "Toolbar delivers both selection actions")
    selections.expectedFulfillmentCount = 2

    try withLanguageMenus(
      onMenuBarSelect: { menuBarSelections.append($0) },
      onToolbarSelect: {
        toolbarSelections.append($0)
        selections.fulfill()
      }
    ) { menuBar, toolbar, appState in
      for menu in [menuBar.recognitionLanguageMenu, toolbar.recognitionLanguageMenu] {
        let selected = try #require(menu.locales.last)
        let other = try #require(menu.locales.first)
        menu.selection(for: selected).wrappedValue = false
        #expect(menu.selection(for: selected).wrappedValue)
        menu.selection(for: other).wrappedValue = true
      }
      #expect(!appState.settings.voiceInput.isVoiceInputEnabled)
    }

    let result = await XCTWaiter.fulfillment(of: [selections], timeout: 2)
    #expect(result == .completed)
    #expect(menuBarSelections == ["en-US", "ja-JP"])
    #expect(toolbarSelections.sorted() == ["en-US", "ja-JP"])
  }

  private func withLanguageMenus(
    voiceEnabled: Bool = false,
    localeCount: Int = 2,
    onMenuBarSelect: @escaping (String) -> Void = { _ in },
    onToolbarSelect: @escaping (String) async -> Void = { _ in },
    check: (MenuBarContent, InputPanelToolbar, AppState) throws -> Void
  ) rethrows {
    let suite = "test-language-menu-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
    defer {
      defaults.removePersistentDomain(forName: suite)
      try? FileManager.default.removeItem(at: directory)
    }
    let appState = AppState(settings: Settings(defaults: defaults))
    appState.settings.voiceInput.isVoiceInputEnabled = voiceEnabled
    appState.settings.voiceInput.speechAnalyzerLocale = "en_US"
    let locales = Array([
      LocaleItem(identifier: "ja-JP", displayName: "Japanese", normalizedKey: SpeechLocale.normalizationKey("ja-JP"), isReserved: true),
      LocaleItem(identifier: "en-US", displayName: "English (US)", normalizedKey: SpeechLocale.normalizationKey("en-US"), isReserved: true),
    ].prefix(localeCount))
    let languages = InputPanelLanguages(
      manager: SpeechAnalyzerLocaleManager(initialReservations: locales))
    let menuBar = MenuBarContent(
      appState: appState, historyStore: HistoryStore(directoryURL: directory), languages: languages,
      onOpenPanel: {}, onCancelInput: {}, onSwitchLanguage: onMenuBarSelect, onQuit: {})
    let toolbar = makeToolbar(appState: appState, languages: languages, onSelect: onToolbarSelect)
    try check(menuBar, toolbar, appState)
  }

  private func makeToolbar(
    appState: AppState, languages: InputPanelLanguages, onSelect: @escaping (String) async -> Void
  ) -> InputPanelToolbar {
    InputPanelToolbar(
      availableWidth: 350,
      isVoiceInputEnabled: appState.settings.voiceInput.isVoiceInputEnabled,
      panelActions: appState.panelActions,
      languages: languages,
      selectedLanguage: appState.settings.voiceInput.speechAnalyzerLocale,
      onSelectLanguage: onSelect,
      scriptSettings: appState.settings.script,
      hasPromptScript: false,
      hotkeyConfig: .default,
      onSwitchEngine: {},
      onUndoScript: {},
      onConfirm: {}
    )
  }
}
