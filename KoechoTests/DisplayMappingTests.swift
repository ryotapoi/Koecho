import AppKit
import Foundation
import KoechoCore
import KoechoPlatform
import KoechoTestSupport
import Testing

@testable import Koecho

@MainActor
@Suite(.failOnUnexpectedAppInput)
struct DisplayMappingTests {
  private enum FallbackPasteError: Error {
    case fallback
  }

  @Test func scriptPresentationMapsBuiltinLabelsAndSymbols() {
    let cases: [(Script, String, String)] = [
      (
        Script(
          id: UUID(),
          builtin: BuiltinScript(feature: .decreaseIndent, indentationWidth: .two)!
        ),
        "",
        "decrease.indent"
      ),
      (
        Script(
          id: UUID(),
          builtin: BuiltinScript(feature: .increaseIndent, indentationWidth: .four)!
        ),
        "",
        "increase.indent"
      ),
      (
        Script(id: UUID(), builtin: BuiltinScript(feature: .blockQuote)!),
        "",
        "text.quote"
      ),
    ]

    for (script, label, symbol) in cases {
      #expect(ScriptPresentation.label(for: script) == label)
      #expect(ScriptPresentation.symbolName(for: script) == symbol)
    }
  }

  @Test func scriptPresentationPreservesCustomNamesAndPromptSymbol() {
    let custom = Script(name: "Rewrite", scriptPath: "rewrite.sh", requiresPrompt: true)

    #expect(ScriptPresentation.label(for: custom) == "Rewrite")
    #expect(ScriptPresentation.symbolName(for: custom) == "text.bubble.fill")
  }

  @Test func renamingCustomScriptKeepsDefaultIconAfterReload() throws {
    let defaults = TemporaryDefaultsSuite().open()
    let settings = ScriptSettings(defaults: defaults)
    var script = Script(name: "Rewrite", scriptPath: "rewrite.sh")
    settings.addScript(script)

    #expect(ScriptPresentation.symbolName(for: script) == "play.fill")
    script.requiresPrompt = true
    settings.updateScript(script)
    #expect(ScriptPresentation.symbolName(for: script) == "text.bubble.fill")
    let renamed = try #require(ScriptPresentation.renaming(script, to: "  Edit Text  "))
    settings.updateScript(renamed)

    let reloaded = ScriptSettings(defaults: defaults)
    var saved = try #require(reloaded.scripts.first { $0.id == script.id })
    #expect(ScriptPresentation.label(for: saved) == "Edit Text")
    #expect(saved.display == nil)
    #expect(ScriptPresentation.symbolName(for: saved) == "text.bubble.fill")
    saved.requiresPrompt = false
    #expect(ScriptPresentation.symbolName(for: saved) == "play.fill")
  }

  @Test(arguments: ["play.fill", ""])
  func renamingAndTogglingPromptPreserveExplicitIcon(_ icon: String) throws {
    let script = Script(name: "Rewrite", scriptPath: "rewrite.sh")
    let selected = try #require(
      ScriptPresentation.selectingSymbol(icon, name: script.name, for: script))
    var renamed = try #require(ScriptPresentation.renaming(selected, to: "Edit Text"))
    renamed.requiresPrompt = true

    #expect(renamed.display == .init(name: "Edit Text", symbolName: icon))
    #expect(ScriptPresentation.symbolName(for: renamed) == icon)
  }

  @Test func displayEditsRejectRemovingBothNameAndIcon() throws {
    let script = Script(name: "Rewrite", scriptPath: "rewrite.sh")
    #expect(ScriptPresentation.selectingSymbol("", name: "  ", for: script) == nil)

    let selected = try #require(
      ScriptPresentation.selectingSymbol("", name: script.name, for: script))
    #expect(ScriptPresentation.renaming(selected, to: "  ") == nil)
  }

  @Test func explicitScriptDisplayUsesOnlySpecifiedElements() {
    var builtin = Script(id: UUID(), builtin: BuiltinScript(feature: .blockQuote)!)
    builtin.display = .init(name: "", symbolName: "star")
    #expect(ScriptPresentation.label(for: builtin).isEmpty)
    #expect(ScriptPresentation.symbolName(for: builtin) == "star")
    #expect(ScriptPresentation.identification(for: builtin) == "star")
    builtin.display = .init(name: "Quote", symbolName: "")
    #expect(ScriptPresentation.symbolName(for: builtin).isEmpty)
    #expect(ScriptPresentation.label(for: builtin) == "Quote")
    builtin.display = .init(name: "Quote", symbolName: "star")
    #expect(ScriptPresentation.label(for: builtin) == "Quote")
    #expect(ScriptPresentation.symbolName(for: builtin) == "star")
  }

  @Test func displayValidationAcceptsAvailableSymbolAndRejectsInvalidPairs() {
    #expect(ScriptPresentation.validatedDisplay(name: "  Title  ", symbolName: "  ") == .init(name: "Title", symbolName: ""))
    #expect(ScriptPresentation.validatedDisplay(name: "  ", symbolName: "  ") == nil)
    #expect(ScriptPresentation.validatedDisplay(name: "Title", symbolName: "not.a.real.symbol.d9") == nil)
    #expect(ScriptPresentation.validatedDisplay(name: "", symbolName: "moon.stars.fill") == .init(name: "", symbolName: "moon.stars.fill"))
  }

  @Test func iconPickerFiltersPresetsAndOffersOneExactCustomSymbol() {
    let all = ScriptSymbolPresets.matchingGroups(query: "", selectedSymbol: "moon.stars.fill")
    #expect(all.last?.id == "custom")
    #expect(all.last?.symbols == ["moon.stars.fill"])

    let filtered = ScriptSymbolPresets.matchingGroups(query: "  arrow. ", selectedSymbol: "moon.stars.fill")
    #expect(filtered.count == 1)
    #expect(filtered[0].symbols == ["arrow.up", "arrow.down", "arrow.left", "arrow.right"])

    let exactPreset = ScriptSymbolPresets.matchingGroups(query: "star", selectedSymbol: "star")
    #expect(!exactPreset.contains { $0.id == "custom" })
    let exactCustom = ScriptSymbolPresets.matchingGroups(query: "  moon.stars.fill  ", selectedSymbol: "star")
    #expect(exactCustom.last?.symbols == ["moon.stars.fill"])
    #expect(ScriptSymbolPresets.matchingGroups(query: "invalid.symbol.d9", selectedSymbol: "star").isEmpty)
  }

  @Test func voiceInputErrorDisplayMessagesCoverAllCases() {
    let appState = makeTestAppState()
    appState.advanceInputPanel(.openWithHotkey(UUID()))
    let coordinator = makeTestVoiceCoordinator(
      appState: appState,
      makeEngine: { MockVoiceInputEngine() }
    )

    let cases: [(VoiceInputEngineError, String)] = [
      (
        .microphoneAccessDenied,
        String(
          localized:
            "Microphone access denied. Open System Settings > Privacy & Security > Microphone.")
      ),
      (
        .modelDownloadFailed(description: "offline"),
        String(localized: "Failed to download speech model: offline")
      ),
      (
        .noAudioInputDevice,
        String(localized: "No audio input device available.")
      ),
      (
        .noCompatibleAudioFormat,
        String(localized: "No compatible audio format available.")
      ),
      (
        .audioFormatConversionNotSupported,
        String(localized: "Audio format conversion not supported.")
      ),
      (
        .audioEngineStartFailed(description: "busy"),
        String(localized: "Failed to start audio engine: busy")
      ),
      (
        .recognitionRestartTimedOut,
        String(localized: "Speech recognition took too long to restart.")
      ),
      (
        .recognitionEnded,
        String(localized: "Speech recognition stopped. Edit the text to try again.")
      ),
      (
        .recognitionError(description: "timed out"),
        String(localized: "Speech recognition error: timed out")
      ),
    ]

    for (error, expectedMessage) in cases {
      coordinator.voiceInput(didEncounterError: error)

      #expect(appState.errorMessage == expectedMessage)
    }
  }

  @Test func voiceInputStatusDisplayMessagesCoverAllCases() {
    let appState = makeTestAppState()
    appState.advanceInputPanel(.openWithHotkey(UUID()))
    let coordinator = makeTestVoiceCoordinator(
      appState: appState,
      makeEngine: { MockVoiceInputEngine() }
    )

    let cases: [(VoiceInputEngineStatus, String)] = [
      (
        .requestingMicrophoneAccess,
        String(localized: "Requesting microphone access...")
      ),
      (
        .downloadingModel,
        String(localized: "Downloading speech model...")
      ),
    ]

    for (status, expectedMessage) in cases {
      coordinator.voiceInput(didUpdateStatus: status)

      #expect(appState.voiceEngineStatus == expectedMessage)
    }

    coordinator.voiceInput(didUpdateStatus: nil)

    #expect(appState.voiceEngineStatus == nil)
  }

  @Test func microphoneFallbackMapsToIndependentNotice() {
    let appState = makeTestAppState()
    appState.advanceInputPanel(.openWithHotkey(UUID()))
    appState.settings.voiceInput.isVoiceInputEnabled = true
    let coordinator = makeTestVoiceCoordinator(
      appState: appState, makeEngine: { MockVoiceInputEngine() })
    appState.errorMessage = "existing error"
    appState.voiceEngineStatus = "existing status"

    coordinator.voiceInput(didUpdateNotice: .microphoneFallback)

    #expect(appState.voiceInputNotice == String(
      localized: "Selected microphone unavailable. Using the system default microphone."))
    #expect(appState.errorMessage == "existing error")
    #expect(appState.voiceEngineStatus == "existing status")
    coordinator.voiceInput(didUpdateNotice: nil)
    #expect(appState.voiceInputNotice == nil)
    #expect(appState.errorMessage == "existing error")
    #expect(appState.voiceEngineStatus == "existing status")
  }

  @Test func pastePermissionMessageFollowsMacOSVersion() {
    let accessibilityMessage = String(
      localized:
        "Enable Koecho in System Settings > Privacy & Security > Accessibility, then retry. If it is already enabled, remove and add the current Koecho again. Restart Koecho only if the permission still does not take effect."
    )
    let protectionOverrideMessage = String(localized: "PastePermission.systemProtectionOverride")
    #expect(protectionOverrideMessage != "PastePermission.systemProtectionOverride")

    #expect(
      InputPanelController.pastePermissionMessage(
        for: OperatingSystemVersion(
          majorVersion: 27, minorVersion: 2, patchVersion: 9)) == accessibilityMessage)
    #expect(
      InputPanelController.pastePermissionMessage(
        for: OperatingSystemVersion(
          majorVersion: 27, minorVersion: 3, patchVersion: 0)) == protectionOverrideMessage)
    #expect(
      InputPanelController.pastePermissionMessage(
        for: OperatingSystemVersion(
          majorVersion: 28, minorVersion: 0, patchVersion: 0)) == protectionOverrideMessage)
  }

  @Test func inputPanelControllerMapsPasteErrorMessages() async {
    let cases: [(any Error, String)] = [
      (
        ClipboardPasterError.accessibilityNotTrusted,
        InputPanelController.pastePermissionMessage(
          for: ProcessInfo.processInfo.operatingSystemVersion)
      ),
      (
        ClipboardPasterError.failedToCreateCGEvent,
        String(localized: "Failed to simulate paste keystroke.")
      ),
      (
        FallbackPasteError.fallback,
        String(describing: FallbackPasteError.fallback)
      ),
    ]

    for (error, expectedMessage) in cases {
      let paster = MockPaster()
      paster.errorToThrow = error
      let ctx = makeController(paster: paster)
      ctx.controller.showPanel()
      ctx.appState.setInputText("hello")

      await ctx.controller.confirm()?.value

      #expect(ctx.appState.errorMessage == expectedMessage)
      #expect(ctx.appState.isInputPanelVisible == true)
      #expect(paster.restoreClipboardCallCount == 1)
    }
  }

  @Test func hotkeyKeyChoiceAllChoicesAreExhaustiveAndOrdered() {
    #expect(
      HotkeyKeyChoice.allChoices
        == [
          HotkeyKeyChoice(modifierKey: .command, side: .left),
          HotkeyKeyChoice(modifierKey: .command, side: .right),
          HotkeyKeyChoice(modifierKey: .shift, side: .left),
          HotkeyKeyChoice(modifierKey: .shift, side: .right),
          HotkeyKeyChoice(modifierKey: .option, side: .left),
          HotkeyKeyChoice(modifierKey: .option, side: .right),
          HotkeyKeyChoice(modifierKey: .control, side: .left),
          HotkeyKeyChoice(modifierKey: .control, side: .right),
          HotkeyKeyChoice(modifierKey: .fn, side: .left),
        ])
  }

  @Test func hotkeyDisplayNamesCoverAllCases() {
    let choiceCases: [(HotkeyKeyChoice, String)] = [
      (
        HotkeyKeyChoice(modifierKey: .command, side: .left),
        String(localized: "Command") + " (" + String(localized: "Left") + ")"
      ),
      (
        HotkeyKeyChoice(modifierKey: .command, side: .right),
        String(localized: "Command") + " (" + String(localized: "Right") + ")"
      ),
      (
        HotkeyKeyChoice(modifierKey: .shift, side: .left),
        String(localized: "Shift") + " (" + String(localized: "Left") + ")"
      ),
      (
        HotkeyKeyChoice(modifierKey: .shift, side: .right),
        String(localized: "Shift") + " (" + String(localized: "Right") + ")"
      ),
      (
        HotkeyKeyChoice(modifierKey: .option, side: .left),
        String(localized: "Option") + " (" + String(localized: "Left") + ")"
      ),
      (
        HotkeyKeyChoice(modifierKey: .option, side: .right),
        String(localized: "Option") + " (" + String(localized: "Right") + ")"
      ),
      (
        HotkeyKeyChoice(modifierKey: .control, side: .left),
        String(localized: "Control") + " (" + String(localized: "Left") + ")"
      ),
      (
        HotkeyKeyChoice(modifierKey: .control, side: .right),
        String(localized: "Control") + " (" + String(localized: "Right") + ")"
      ),
      (
        HotkeyKeyChoice(modifierKey: .fn, side: .left),
        String(localized: "Fn (Globe)")
      ),
      (
        HotkeyKeyChoice(modifierKey: .fn, side: .right),
        String(localized: "Fn (Globe)")
      ),
    ]

    for (choice, expectedDisplayName) in choiceCases {
      #expect(choice.displayName == expectedDisplayName)
    }

    let tapModeCases: [(TapMode, String)] = [
      (.singleToggle, String(localized: "Single Tap (toggle show/confirm)")),
      (.doubleTapToShow, String(localized: "Double Tap to show, Single Tap to confirm")),
    ]

    for (tapMode, expectedDisplayName) in tapModeCases {
      #expect(tapMode.displayName == expectedDisplayName)
    }
  }

  @Test func hotkeyModifierBadgesCoverAllCases() {
    let cases: [(ModifierKey, String)] = [
      (.command, "\u{2318}"),
      (.shift, "\u{21E7}"),
      (.option, "\u{2325}"),
      (.control, "\u{2303}"),
      (.fn, "fn"),
    ]

    for (modifierKey, expectedBadge) in cases {
      let config = HotkeyConfig(
        modifierKey: modifierKey,
        side: .left,
        tapMode: .singleToggle
      )

      #expect(config.modifierBadge == expectedBadge)
    }
  }
}
