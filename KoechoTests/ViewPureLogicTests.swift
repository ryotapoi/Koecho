import Foundation
import KoechoCore
import KoechoPlatform
import Testing

@testable import Koecho

@MainActor
struct ViewPureLogicTests {
  @Test(arguments: [
    ("ja", "ダウンロードに失敗しました: 接続エラー"),
    ("en", "Download failed: 接続エラー"),
  ])
  func speechModelDownloadFailureIncludesLocalizedPrefixAndDetail(
    localeIdentifier: String, expected: String
  ) {
    var message = LocalizedStringResource.downloadFailed("接続エラー")
    message.locale = Locale(identifier: localeIdentifier)

    #expect(String(localized: message) == expected)
  }

  @Test func languageMenuRequiresMultipleAvailableLanguages() {
    let languages = InputPanelLanguages()
    #expect(!languages.hasMultipleLanguages)
    languages.locales = [
      LocaleItem(
        identifier: "ja_JP", displayName: "Japanese", normalizedKey: "ja--JP", isReserved: true)
    ]
    #expect(!languages.hasMultipleLanguages)
    languages.locales.append(
      LocaleItem(
        identifier: "en_US", displayName: "English", normalizedKey: "en--US", isReserved: true)
    )
    #expect(languages.hasMultipleLanguages)
  }

  @Test func languageCodesFitFiveCharactersAndPreserveRegionalDistinctions() {
    #expect(InputPanelLanguages.displayCode(for: "ja_JP") == "ja-JP")
    #expect(InputPanelLanguages.displayCode(for: "en-US") == "en-US")
    #expect(InputPanelLanguages.displayCode(for: "en_GB") == "en-GB")
    #expect(InputPanelLanguages.displayCode(for: "yue_CN") == "yueCN")
    #expect(InputPanelLanguages.displayCode(for: "zh_CN") == "zh-CN")
  }

  @Test func duplicatePatternsCountsEachPatternOncePerRule() {
    let rules = [
      ReplacementRule(patterns: ["alpha", "alpha", ""], replacement: "one"),
      ReplacementRule(patterns: ["beta"], replacement: "two"),
      ReplacementRule(patterns: ["alpha", "gamma"], replacement: "three"),
      ReplacementRule(pattern: "beta", replacement: "four", usesRegularExpression: true),
      ReplacementRule(pattern: "", replacement: "empty", usesRegularExpression: true),
    ]

    let duplicates = ReplacementRuleManagementViewLogic.duplicatePatterns(in: rules)

    #expect(duplicates == ["alpha", "beta"])
  }

  @Test func filteredEntriesReturnsAllEntriesForEmptySearchText() {
    let entries = makeHistoryEntries()

    let filtered = HistoryViewLogic.filteredEntries(searchText: "", entries: entries)

    #expect(filtered == entries)
  }

  @Test func onlySuccessfulHistoryCopiesShowFeedback() {
    let entryID = UUID()
    let otherEntryID = UUID()

    #expect(
      HistoryViewLogic.copiedEntryID(
        afterCopying: entryID, succeeded: true, previouslyCopied: otherEntryID) == entryID)
    #expect(
      HistoryViewLogic.copiedEntryID(
        afterCopying: entryID, succeeded: false, previouslyCopied: nil) == nil)
    #expect(
      HistoryViewLogic.copiedEntryID(
        afterCopying: entryID, succeeded: false, previouslyCopied: entryID) == nil)
    #expect(
      HistoryViewLogic.copiedEntryID(
        afterCopying: entryID, succeeded: false, previouslyCopied: otherEntryID) == otherEntryID)
  }

  @Test func filteredEntriesUsesLocalizedStandardContains() {
    let entries = makeHistoryEntries()

    let filtered = HistoryViewLogic.filteredEntries(searchText: "meeting", entries: entries)

    #expect(filtered == [entries[1]])
  }

  @Test func loadFailureDescriptionsAreEmptyWhenNothingFailed() {
    let descriptions = KoechoApp.loadFailureDescriptions(
      settingsFailures: [],
      historyIsUnavailable: false
    )

    #expect(descriptions.isEmpty)
  }

  @Test func loadFailureDescriptionsIncludeHistoryWhenOnlyHistoryFailed() {
    let descriptions = KoechoApp.loadFailureDescriptions(
      settingsFailures: [],
      historyIsUnavailable: true
    )

    #expect(descriptions == [
      "History could not be loaded. It is protected, and new entries are not being recorded. Reset it from the History settings page to resume recording."
    ])
  }

  @Test func loadFailureDescriptionsCombineSettingsAndHistoryFailures() {
    let descriptions = KoechoApp.loadFailureDescriptions(
      settingsFailures: [.scripts],
      historyIsUnavailable: true
    )

    #expect(descriptions == [
      "Scripts are protected until you reset them.",
      "History could not be loaded. It is protected, and new entries are not being recorded. Reset it from the History settings page to resume recording.",
    ])
  }

  @Test(arguments: [
    (SettingsKey.scripts, "Scripts are protected"),
    (.builtinScriptsRegistered, "built-in script registration status"),
    (.replacementRules, "Replacement rules are protected"),
    (.autoRunScriptId, "Auto-run on Confirm was cleared"),
    (.autoRunShortcut, "Auto-run cycle"),
    (.scriptTimeout, "Timeout in Script Settings"),
    (.replacementAllShortcut, "Replace All"),
    (.replacementShortcut, "Replacement"),
    (.nextReplacementCandidateShortcut, "Next replacement candidate"),
    (.previousReplacementCandidateShortcut, "Previous replacement candidate"),
    (.isAutoReplacementEnabled, "Auto-replace"),
    (.nextLanguageShortcut, "Switch to next language"),
    (.voiceInputShortcut, "Voice input"),
    (.pasteDelay, "Clipboard restore delay (sec)"),
    (.pinsApplicationAtInputStart, "Paste into the app active when input starts"),
    (.isHistoryEnabled, "Enable History"),
    (.historyMaxCount, "Max entries"),
    (.historyRetentionDays, "Retention days"),
    (.hotkeyConfig, "Modifier Key"),
    (.isVolumeDuckingEnabled, "Lower system volume while input panel is open"),
    (.volumeDuckingLevel, "Target volume"),
    (.voiceInputMode, "Enable voice input"),
    (.speechAnalyzerLocale, "Language"),
    (.audioInputDeviceUID, "Microphone was reset to System Default"),
    (.audioInputDeviceName, "The saved Microphone name was cleared"),
  ])
  func loadFailureDescriptionsNameEachSetting(failure: SettingsKey, name: String) throws {
    let descriptions = KoechoApp.loadFailureDescriptions(
      settingsFailures: [failure], historyIsUnavailable: false
    )
    let description = try #require(descriptions.first)
    #expect(descriptions.count == 1)
    #expect(description.localizedCaseInsensitiveContains(name))
  }

  @Test func loadFailureDescriptionsReportWhatRecoveredAndWhatRemainsProtected() {
    let descriptions = KoechoApp.loadFailureDescriptions(
      settingsFailures: [.pasteDelay, .voiceInputShortcut, .historyMaxCount, .historyRetentionDays,
                         .audioInputDeviceUID, .audioInputDeviceName],
      historyIsUnavailable: false
    )

    #expect(descriptions.count == 4)
    #expect(descriptions.contains { $0.contains("restored the default values") && $0.contains("Clipboard restore delay") })
    #expect(descriptions.contains { $0.contains("cleared the shortcut assignments") && $0.contains("Voice input") })
    #expect(descriptions.contains { $0.contains("Microphone was reset to System Default") })
    #expect(descriptions.contains {
      $0.contains("History cleanup is paused") && $0.contains("Max entries") && $0.contains("Retention days")
    })
  }

  @Test func levelColorUsesExpectedThresholds() {
    #expect(InputLevelMeterLogic.levelColor(for: 0.0) == .green)
    #expect(InputLevelMeterLogic.levelColor(for: 0.7) == .green)
    #expect(InputLevelMeterLogic.levelColor(for: 0.7001) == .yellow)
    #expect(InputLevelMeterLogic.levelColor(for: 0.9) == .yellow)
    #expect(InputLevelMeterLogic.levelColor(for: 0.9001) == .red)
  }

  private func makeHistoryEntries() -> [HistoryEntry] {
    [
      HistoryEntry(
        id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
        text: "Draft release notes",
        timestamp: Date(timeIntervalSince1970: 1)
      ),
      HistoryEntry(
        id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!,
        text: "Meeting transcript",
        timestamp: Date(timeIntervalSince1970: 2)
      ),
      HistoryEntry(
        id: UUID(uuidString: "00000000-0000-0000-0000-000000000003")!,
        text: "買い物メモ",
        timestamp: Date(timeIntervalSince1970: 3)
      ),
    ]
  }
}
