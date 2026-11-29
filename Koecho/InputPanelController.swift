import AppKit
import KoechoCore
import KoechoPlatform
import SwiftUI
import os

@MainActor @Observable
final class InputPanelController {
  private enum ConfirmationPaste {
    case idle
    case waiting(openRequested: Bool)
  }

  private let logger = Logger(subsystem: Logger.koechoSubsystem, category: "InputPanelController")
  private let appState: AppState
  private let foregroundApplications: ForegroundApplications
  private let paster: any Pasting
  private let historyStore: HistoryStore
  @ObservationIgnored private var confirmationPaste: ConfirmationPaste = .idle
  @ObservationIgnored private var restoredScriptInput: String?
  private var processingConfirmationID: UUID?
  var isProcessingConfirmation: Bool { processingConfirmationID != nil }
  @ObservationIgnored private var textView: VoiceInputTextView?
  let panel: InputPanel
  @ObservationIgnored private var replacementService: ReplacementService!
  @ObservationIgnored private var scriptService: ScriptExecutionService!
  @ObservationIgnored private(set) var shortcutScriptTask: Task<Void, Never>?
  private let panelLanguages = InputPanelLanguages()
  var availableLocales: [LocaleItem] {
    get { panelLanguages.locales }
    set { panelLanguages.locales = newValue }
  }
  @ObservationIgnored private(set) var languageShortcutTask: Task<Void, Never>?
  @ObservationIgnored private(set) var voiceShortcutTask: Task<Void, Never>?
  // Internal getter so tests can reach local finalization state directly instead of
  // production-unused forwarding properties on the controller.
  @ObservationIgnored private(set) var voiceCoordinator: VoiceInputCoordinator!
  @ObservationIgnored private var lifecycleManager: PanelLifecycleManager!

  init(
    appState: AppState,
    foregroundApplications: ForegroundApplications,
    selectedTextReader: any SelectedTextReading,
    paster: any Pasting,
    makeScriptRunner: @escaping () -> ScriptRunner,
    makeEngine: (() -> any VoiceInputEngine)? = nil,
    historyStore: HistoryStore,
    ducker: any VolumeDucking
  ) {
    self.appState = appState
    self.foregroundApplications = foregroundApplications
    self.paster = paster
    self.historyStore = historyStore

    self.panel = InputPanel(contentRect: NSRect(x: 0, y: 0, width: 480, height: 240))

    self.lifecycleManager = PanelLifecycleManager(
      appState: appState,
      selectedTextReader: selectedTextReader,
      ducker: ducker,
      panel: panel
    )

    let engineFactory =
      makeEngine ?? { () -> any VoiceInputEngine in
        let locale = Locale(identifier: appState.settings.voiceInput.speechAnalyzerLocale)
        return SpeechAnalyzerEngine(
          locale: locale,
          deviceUID: appState.settings.voiceInput.audioInputDeviceUID
        )
      }

    self.voiceCoordinator = VoiceInputCoordinator(
      appState: appState,
      makeEngine: engineFactory
    )

    self.replacementService = ReplacementService(
      appState: appState,
      voiceCoordinator: voiceCoordinator,
      isProcessingConfirmation: { [weak self] in self?.isProcessingConfirmation ?? false }
    )

    self.scriptService = ScriptExecutionService(
      appState: appState,
      makeScriptRunner: makeScriptRunner,
      voiceCoordinator: voiceCoordinator,
      isProcessingConfirmation: { [weak self] in self?.isProcessingConfirmation ?? false }
    )

    voiceCoordinator.onReplacementInput = { [weak self] in
      self?.replacementService.handleInput()
    }
    voiceCoordinator.onCursorAutoReplacement = { [weak self] in
      guard let self, self.appState.settings.replacement.isAutoReplacementEnabled else { return }
      self.replacementService.applyOrPreview()
    }

    configureContentView()
    configurePanelCallbacks()

    panel.setFrameAutosaveName("InputPanel")
    if UserDefaults.standard.string(forKey: "NSWindow Frame InputPanel") == nil {
      panel.center()
    }
    logger.info("InputPanelController initialized")
  }

  convenience init(
    appState: AppState, foregroundApplications: ForegroundApplications, historyStore: HistoryStore
  ) {
    self.init(
      appState: appState,
      foregroundApplications: foregroundApplications,
      selectedTextReader: SelectedTextReader(),
      paster: ClipboardPaster(),
      makeScriptRunner: { ScriptRunner(timeout: appState.settings.script.scriptTimeout) },
      historyStore: historyStore,
      ducker: OutputVolumeDucker(settings: appState.settings.volumeDucking)
    )
  }

  // MARK: - Panel lifecycle

  func showPanel() {
    if case .waiting = confirmationPaste {
      confirmationPaste = .waiting(openRequested: true)
      return
    }

    if appState.isInputPanelVisible {
      logger.debug("Panel already visible, refocusing")
      panel.makeKeyAndOrderFront(nil)
      return
    }

    let voiceEnabled = appState.settings.voiceInput.isVoiceInputEnabled
    lifecycleManager.show(from: foregroundApplications.beginPanelRound(), duckVolume: voiceEnabled)
    if voiceEnabled {
      voiceCoordinator.prepareForShow()
    } else { voiceCoordinator.resetState() }
    clearTextView(startEngine: voiceEnabled)

    logger.info("Panel shown, isKeyWindow: \(self.panel.isKeyWindow)")
  }

  @discardableResult
  func confirm() -> Task<Void, Never>? {
    guard appState.isInputPanelVisible, !isProcessingConfirmation, !appState.isRunningScript
    else { return nil }
    guard let targetApp = foregroundApplications.pasteTargetAtConfirm() else {
      appState.errorMessage = String(localized: "No paste target application")
      return nil
    }
    let confirmationID = UUID()
    processingConfirmationID = confirmationID
    let autoScript = appState.settings.script.autoRunScript
    return Task.immediate { @MainActor in
      await completeConfirmation(confirmationID, targetApp: targetApp, autoScript: autoScript)
    }
  }

  private func completeConfirmation(
    _ confirmationID: UUID, targetApp: NSRunningApplication, autoScript: Script?
  ) async {
    defer {
      if processingConfirmationID == confirmationID {
        let finishedPaste = confirmationPaste
        confirmationPaste = .idle
        endConfirmation()
        if case .waiting(openRequested: true) = finishedPaste { showPanel() }
      }
    }
    appState.discardScriptUndo()
    if let textView, textView.hasMarkedText() {
      textView.commitMarkedTextIfNeeded()
      appState.setInputText(textView.finalizedString)
    }
    textView?.isEditable = false

    let suspensionID: UUID?
    if autoScript != nil {
      suspensionID = voiceCoordinator.suspendInput(forConfirmation: true)
      appState.isRunningScript = true
    } else {
      suspensionID = nil
    }
    defer {
      if processingConfirmationID == confirmationID {
        appState.isRunningScript = false
        if let suspensionID { voiceCoordinator.finishSuspension(suspensionID, resume: false) }
      }
    }
    guard let rawText = await finalizeVoiceInput(confirmationID: confirmationID) else { return }
    let scriptInput: String
    if let restoredScriptInput, rawText.utf8.elementsEqual(restoredScriptInput.utf8) {
      scriptInput = restoredScriptInput
    } else {
      restoredScriptInput = nil
      let replacedText = appState.settings.replacement.isAutoReplacementEnabled
        ? replacementService.applyRules(to: rawText) : rawText
      scriptInput = replacedText.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    guard !scriptInput.isEmpty else {
      dismissAsEmptyConfirm()
      return
    }

    guard let preparedText = await applyAutoRunScript(autoScript, to: scriptInput, confirmationID: confirmationID) else { return }
    guard processingConfirmationID == confirmationID, appState.isInputPanelVisible else { return }
    appState.retainLastContent(preparedText)
    await pasteAndRecord(
      preparedText, to: targetApp, scriptInput: autoScript == nil ? nil : scriptInput)
  }

  /// Confirm phase 1: stop voice input and collect the finalized text,
  /// clearing the text view.
  private func finalizeVoiceInput(confirmationID: UUID) async -> String? {
    replacementService.clearPreviews()
    await voiceCoordinator.stopEngine()
    guard processingConfirmationID == confirmationID, appState.isInputPanelVisible else { return nil }
    voiceCoordinator.finalizeRemainingVolatile()

    let rawText: String
    if let textView {
      let tvString = textView.finalizedString
      rawText = tvString.isEmpty ? appState.inputText : tvString
    } else {
      rawText = appState.inputText
    }
    textView?.replaceText("")
    return rawText
  }

  /// Confirm phase 2 (empty result): treat the confirm as a cancel.
  private func dismissAsEmptyConfirm() {
    paster.restoreClipboard()
    resetStateAndHidePanel()
    logger.info("confirm() with empty text, treated as cancel")
  }

  /// Shared teardown: resets voice-input state, clears panel app state,
  /// and hides the panel.
  private func resetStateAndHidePanel() {
    restoredScriptInput = nil
    voiceCoordinator.resetState()
    lifecycleManager.clearState()
    lifecycleManager.hide()
  }

  /// Confirm phase 3: run the configured auto-run script on `text`.
  /// Returns the text to paste, or nil when the confirm was cancelled
  /// mid-flight or the script failed (the error is surfaced here).
  private func applyAutoRunScript(_ autoScript: Script?, to text: String, confirmationID: UUID) async -> String? {
    guard let autoScript else { return text }
    guard appState.isInputPanelVisible else { return nil }

    appState.setInputText(text)
    textView?.replaceText(text)

    do {
      let transformed = try await scriptService.runAutoScript(autoScript, on: text)
      guard appState.isInputPanelVisible, processingConfirmationID == confirmationID else { return nil }
      return transformed
    } catch is CancellationError {
      return nil
    } catch {
      guard appState.isInputPanelVisible, processingConfirmationID == confirmationID else { return nil }
      appState.setInputText(text)
      textView?.replaceText(text)
      appState.errorMessage = scriptService.scriptErrorMessage(for: error, script: autoScript)
      return nil
    }
  }

  /// Confirm phase 4: hide the panel and paste. Record history on success.
  private func pasteAndRecord(
    _ text: String, to targetApp: NSRunningApplication, scriptInput: String?
  ) async {
    confirmationPaste = .waiting(openRequested: false)
    resetStateAndHidePanel()

    do {
      try await paster.paste(
        text: text, to: targetApp, using: .general,
        pasteDelay: appState.settings.paste.pasteDelay)
      historyStore.add(text: text, settings: appState.settings.history)
      logger.info("Paste completed successfully")
    } catch {
      paster.restoreClipboard()
      restoredScriptInput = scriptInput
      restorePanelAfterPasteFailure(text: scriptInput ?? text, error: error)
      confirmationPaste = .idle
      logger.error("Paste failed: \(error)")
    }
  }

  /// Restores only the finalized input state after a paste failure. It deliberately
  /// bypasses `showPanel()` to restore the editor without starting voice input.
  private func restorePanelAfterPasteFailure(text: String, error: any Error) {
    appState.isInputPanelVisible = true
    appState.setInputText(text)
    appState.errorMessage = errorMessage(for: error)
    panel.makeKeyAndOrderFront(nil)
    clearTextView(startEngine: false)
  }

  func cancel() {
    guard appState.isInputPanelVisible, case .idle = confirmationPaste else {
      logger.debug("cancel() ignored (not visible or confirming)")
      return
    }

    appState.retainLastContent(textView?.string ?? appState.inputText)
    scriptService.cancelExecution()
    voiceCoordinator.cancelEngine()
    paster.restoreClipboard()
    replacementService.clearPreviews()
    resetStateAndHidePanel()
    endConfirmation()

    logger.info("Panel cancelled and hidden")
  }

  private func endConfirmation() {
    processingConfirmationID = nil
    textView?.isEditable = !appState.isRunningScript
  }

  func switchEngine() async {
    guard appState.isInputPanelVisible, !isProcessingConfirmation else { return }
    await voiceCoordinator.switchEngine()
  }

  func selectLanguage(_ identifier: String) async {
    guard !isProcessingConfirmation,
      SpeechLocale.normalizationKey(identifier)
        != SpeechLocale.normalizationKey(appState.settings.voiceInput.speechAnalyzerLocale)
    else { return }
    appState.settings.voiceInput.speechAnalyzerLocale = identifier
    if appState.settings.voiceInput.isVoiceInputEnabled {
      await switchEngine()
    }
  }

  private func cycleLanguage() async {
    guard appState.isInputPanelVisible, !isProcessingConfirmation else { return }
    let manager = SpeechAnalyzerLocaleManager()
    guard let next = manager.nextSelection(
      currentSelection: appState.settings.voiceInput.speechAnalyzerLocale, items: availableLocales
    ) else { return }
    await selectLanguage(next)
  }

  func toggleVoiceInput() async {
    guard appState.isInputPanelVisible, !isProcessingConfirmation else { return }

    if !appState.settings.voiceInput.isVoiceInputEnabled {
      appState.settings.voiceInput.isVoiceInputEnabled = true
      await voiceCoordinator.switchEngine()
    } else {
      appState.settings.voiceInput.isVoiceInputEnabled = false
      await voiceCoordinator.disableEngine()
    }
  }

  // MARK: - Text editing

  func handleTextChanged(_ text: String) {
    restoredScriptInput = nil
    if let textView, !textView.hasMarkedText() {
      appState.setInputText(text)
    } else if textView?.hasMarkedText() == true {
      appState.discardScriptUndo()
    }
    appState.errorMessage = nil
    replacementService.handleInput()
    voiceCoordinator.handleTextChanged()
  }

  func cancelPrompt() {
    voiceCoordinator.currentVoiceTarget = .textEditor
    scriptService.cancelPrompt()
  }

  func undoLastScript() {
    scriptService.undoLastScript()
  }

  // MARK: - Private

  private func configureContentView() {
    let hostingView = NSHostingView(
      rootView: InputPanelContent(
        appState: appState,
        languages: panelLanguages,
        isProcessingConfirmation: { [weak self] in self?.isProcessingConfirmation ?? false },
        onSelectLanguage: { [weak self] identifier in
          await self?.selectLanguage(identifier)
        },
        onExecuteScript: { [weak self] script in
          await self?.scriptService.execute(script)
        },
        onConfirm: { [weak self] in
          self?.confirm()
        },
        onSwitchEngine: { [weak self] in
          await self?.toggleVoiceInput()
        },
        onCancelPrompt: { [weak self] in
          self?.cancelPrompt()
        },
        onUndoScript: { [weak self] in
          self?.undoLastScript()
        },
        onPromptFocused: { [weak self] in
          guard let self else { return }
          self.voiceCoordinator.currentVoiceTarget = .prompt
        },
        onAddReplacementRule: { [weak self] rule in
          self?.replacementService.addRule(rule)
        },
        onTextChanged: { [weak self] text in
          self?.handleTextChanged(text)
        },
        onTextCommitted: { [weak self] in
          self?.handleTextCommitted()
        },
        onRefreshReplacementCandidates: { [weak self] in
          self?.replacementService.refreshCandidates()
        },
        onTextViewCreated: { [weak self] view in
          guard let self else { return }
          self.handleTextViewCreated(view)
        },
        onFocusTextEditor: { [weak self] in
          self?.voiceCoordinator.currentVoiceTarget = .textEditor
          self?.focusTextView()
        }
      ))
    let minimumSize = panel.minSize
    panel.contentView = hostingView
    hostingView.layoutSubtreeIfNeeded()
    // AppKit ignores minSize when hosting content participates in Auto Layout.
    NSLayoutConstraint.activate([
      hostingView.widthAnchor.constraint(greaterThanOrEqualToConstant: minimumSize.width),
      hostingView.heightAnchor.constraint(greaterThanOrEqualToConstant: minimumSize.height),
    ])
  }

  private func configurePanelCallbacks() {
    panel.onEscape = { [weak self] in
      guard let self else { return }
      if !self.isProcessingConfirmation,
        self.appState.promptScript != nil, !self.appState.isRunningScript
      {
        self.cancelPrompt()
      } else {
        self.cancel()
      }
    }

    panel.onShortcutKey = { [weak self] shortcut in
      guard let self else { return false }
      if let aShortcut = self.appState.settings.script.autoRunShortcutKey,
        shortcut == aShortcut
      {
        self.scriptService.cycleAutoRunScript()
        return true
      }
      if let rShortcut = self.appState.settings.replacement.replacementShortcutKey,
        shortcut == rShortcut,
        !self.appState.settings.replacement.replacementRules.isEmpty
      {
        self.replacementService.replaceSelection()
        return true
      }
      if let shortcutKey = self.appState.settings.replacement.replacementAllShortcutKey,
        shortcut == shortcutKey,
        !self.appState.settings.replacement.replacementRules.isEmpty
      {
        self.replacementService.replaceAll()
        return true
      }
      if let script = self.appState.settings.script.scripts.first(where: {
        $0.shortcutKey == shortcut
      }) {
        guard !self.isProcessingConfirmation else { return true }
        self.shortcutScriptTask = Task { @MainActor in
          await self.scriptService.execute(script)
        }
        return true
      }
      if self.appState.settings.voiceInput.nextLanguageShortcutKey == shortcut,
        self.appState.isInputPanelVisible, !self.isProcessingConfirmation
      {
        self.languageShortcutTask = Task { @MainActor in await self.cycleLanguage() }
        return true
      }
      if self.appState.settings.voiceInput.voiceInputShortcutKey == shortcut,
        self.appState.isInputPanelVisible {
        guard !self.isProcessingConfirmation else { return true }
        self.voiceShortcutTask = Task { @MainActor in
          await self.toggleVoiceInput()
        }
        return true
      }
      if let textView = self.textView, self.panel.firstResponder === textView,
        !self.isProcessingConfirmation
      {
        let settings = self.appState.settings.replacement
        if settings.nextReplacementCandidateShortcutKey == shortcut {
          self.replacementService.navigateCandidates(.next)
          return true
        }
        if settings.previousReplacementCandidateShortcutKey == shortcut {
          self.replacementService.navigateCandidates(.previous)
          return true
        }
      }
      return false
    }
  }

  private func handleTextViewCreated(_ view: VoiceInputTextView) {
    textView = view
    voiceCoordinator.textView = view
    replacementService.textView = view
    scriptService.textView = view
    view.onDisplayTextChanged = { [weak self, weak view] in
      guard let self, let view else { return }
      if !self.isProcessingConfirmation, let restoredScriptInput = self.restoredScriptInput,
        !view.finalizedString.utf8.elementsEqual(restoredScriptInput.utf8)
      {
        self.restoredScriptInput = nil
      }
      self.replacementService.refreshCandidates()
    }
    view.onCursorMoved = { [weak self] position in
      guard let self, !self.isProcessingConfirmation else { return }
      self.voiceCoordinator.handleCursorMoved(position)
    }
    view.onVolatileFinalized = { [weak self] in
      self?.voiceCoordinator.recordLocalFinalization()
    }
  }

  private func handleTextCommitted() {
    if let textView {
      appState.setInputText(textView.string)
    }
    replacementService.clearPreviews()
    replacementService.handleInput()
  }

  private func focusTextView() {
    guard let textView else { return }
    textView.makeFirstResponder(in: panel)
  }

  private func clearTextView(startEngine: Bool) {
    if textView?.window != nil {
      resetTextViewContent(startEngine: startEngine)
    } else {
      // Right after makeKeyAndOrderFront the SwiftUI layout may not be done
      // and textView.window is nil; retry one runloop cycle later.
      Task { [weak self] in
        self?.resetTextViewContent(startEngine: startEngine)
      }
    }
  }

  private func resetTextViewContent(startEngine: Bool) {
    guard let textView else { return }
    textView.replaceText(appState.inputText)
    if textView.window != nil {
      textView.makeFirstResponder(in: panel)
      let endOfText = NSRange(location: (textView.string as NSString).length, length: 0)
      textView.setSelectedRange(endOfText)
      textView.scrollRangeToVisible(endOfText)
      voiceCoordinator.moveVoiceInsertionPoint(toEndOf: textView.string)
    }
    if startEngine {
      voiceCoordinator.startEngine()
    }
  }

  private func errorMessage(for error: any Error) -> String {
    switch error {
    case ClipboardPasterError.accessibilityNotTrusted:
      String(
        localized:
          "Enable Koecho in System Settings > Privacy & Security > Accessibility, then retry. If it is already enabled, remove and add the current Koecho again. Restart Koecho only if the permission still does not take effect."
      )
    case ClipboardPasterError.targetAppTerminated:
      String(localized: "Paste target application has been terminated.")
    case ClipboardPasterError.failedToCreateCGEvent:
      String(localized: "Failed to simulate paste keystroke.")
    default:
      String(describing: error)
    }
  }

}
