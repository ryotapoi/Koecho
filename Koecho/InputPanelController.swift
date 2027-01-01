import AppKit
import Foundation
import KoechoCore
import KoechoPlatform
import SwiftUI
import os

@MainActor @Observable
final class InputPanelController {
  private let logger = Logger(subsystem: Logger.koechoSubsystem, category: "InputPanelController")
  private let appState: AppState
  private let foregroundApplications: ForegroundApplications
  private let paster: any Pasting
  private let historyStore: HistoryStore
  var isProcessingConfirmation: Bool { appState.inputPanel.isConfirming }
  @ObservationIgnored private var textView: VoiceInputTextView?
  let panel: InputPanel
  @ObservationIgnored private var replacementService: ReplacementService!
  @ObservationIgnored private var scriptService: ScriptExecutionService!
  @ObservationIgnored private(set) var shortcutScriptTask: Task<Void, Never>?
  private let panelLanguages: InputPanelLanguages
  @ObservationIgnored private(set) var languageShortcutTask: Task<Void, Never>?
  @ObservationIgnored private(set) var voiceShortcutTask: Task<Void, Never>?
  @ObservationIgnored private(set) var voiceCoordinator: VoiceInputCoordinator!
  @ObservationIgnored private var lifecycleManager: PanelLifecycleManager!
  @ObservationIgnored private var isQuitting = false

  typealias VoiceEngineFactory = (
    Locale, String?, @escaping @MainActor () -> Void
  ) -> any VoiceInputEngine

  init(
    appState: AppState,
    foregroundApplications: ForegroundApplications,
    selectedTextReader: any SelectedTextReading,
    paster: any Pasting,
    makeScriptRunner: @escaping () -> ScriptRunner,
    makeEngine: VoiceEngineFactory? = nil,
    historyStore: HistoryStore,
    ducker: any VolumeDucking,
    languages: InputPanelLanguages = InputPanelLanguages(),
    makePanel: @MainActor (NSRect) -> InputPanel = InputPanel.init(contentRect:),
    configureInitialFrame: (InputPanel) -> Void
  ) {
    self.appState = appState
    self.foregroundApplications = foregroundApplications
    self.paster = paster
    self.historyStore = historyStore
    self.panelLanguages = languages

    self.panel = makePanel(NSRect(x: 0, y: 0, width: 480, height: 240))

    self.lifecycleManager = PanelLifecycleManager(
      appState: appState,
      selectedTextReader: selectedTextReader,
      ducker: ducker,
      panel: panel
    )

    self.voiceCoordinator = VoiceInputCoordinator(
      appState: appState,
      makeEngine: {
        let settings = appState.settings.voiceInput
        let locale = Locale(identifier: settings.speechAnalyzerLocale)
        let deviceUID = settings.audioInputDeviceUID
        let onModelPrepared: @MainActor () -> Void = {
          Task { await languages.manager.refreshReservations() }
        }
        if let makeEngine { return makeEngine(locale, deviceUID, onModelPrepared) }
        if settings.speechAnalyzerLocale == SpeechLocale.haasJapanese {
          return HaasVoiceInputEngine(deviceUID: deviceUID, installation: languages.manager.haas, settings: settings)
        }
        return SpeechAnalyzerEngine(locale: locale, deviceUID: deviceUID, onModelPrepared: onModelPrepared)
      }
    )

    self.replacementService = ReplacementService(
      appState: appState,
      voiceCoordinator: voiceCoordinator
    )

    self.scriptService = ScriptExecutionService(
      appState: appState,
      makeScriptRunner: makeScriptRunner,
      voiceCoordinator: voiceCoordinator
    )

    scriptService.commitPromptComposition = { [weak self] in
      guard let self, let text = self.panel.commitFieldComposition() else { return }
      self.handlePromptEdited(text)
    }
    voiceCoordinator.onReplacementInput = { [weak self] in
      self?.replacementService.handleInput()
    }
    voiceCoordinator.onCaptureWillStart = { await ducker.captureWillStart() }
    voiceCoordinator.onCaptureStarted = { ducker.captureDidStart() }
    voiceCoordinator.onCaptureWillStop = { ducker.captureWillStop() }
    voiceCoordinator.onCursorAutoReplacement = { [weak self] in
      guard let self, self.appState.settings.replacement.isAutoReplacementEnabled else { return }
      self.replacementService.applyOrPreview()
    }

    configureContentView()
    configurePanelCallbacks()

    configureInitialFrame(panel)
    logger.info("InputPanelController initialized")
  }

  convenience init(
    appState: AppState, foregroundApplications: ForegroundApplications, paster: any Pasting,
    historyStore: HistoryStore, languages: InputPanelLanguages,
    configureInitialFrame: (InputPanel) -> Void
  ) {
    self.init(
      appState: appState,
      foregroundApplications: foregroundApplications,
      selectedTextReader: SelectedTextReader(),
      paster: paster,
      makeScriptRunner: { ScriptRunner(timeout: appState.settings.script.scriptTimeout) },
      historyStore: historyStore,
      ducker: OutputVolumeDucker(
        settings: appState.settings.volumeDucking, voiceInput: appState.settings.voiceInput),
      languages: languages,
      configureInitialFrame: configureInitialFrame
    )
  }

  func showPanel() {
    guard !isQuitting else { return }
    switch appState.inputPanel {
    case .pasting:
      appState.advanceInputPanel(.hotkeyDuringPaste)
    case .closed:
      openPanel(.openWithHotkey(UUID()))
    case .deferredOpen:
      openPanel(.openDeferred(UUID()))
    case .editing, .manualStopping, .manual, .stopping, .stopped, .auto:
      panel.makeKeyAndOrderFront(nil)
    }
  }

  private func openPanel(_ action: InputPanelState.Action) {
    guard case .editing(let editor) = appState.advanceInputPanel(action) else { return }
    textView?.isEditable = true
    let voiceEnabled = appState.settings.voiceInput.isVoiceInputEnabled
    let openingApplication = foregroundApplications.beginPanelRound(
      pinInitialApplication: appState.settings.paste.pinsApplicationAtInputStart
    )
    appState.voiceReadiness = voiceEnabled ? .preparing : .off
    lifecycleManager.show(from: openingApplication)
    if voiceEnabled { voiceCoordinator.prepareForShow() }
    else { voiceCoordinator.resetState() }
    clearTextView(in: editor.round, startEngine: voiceEnabled)
    if historyStore.consumeAddFailure() {
      appState.errorMessage = String(localized: "Could Not Save Previous History Entry")
    }
    logger.info("Panel shown, isKeyWindow: \(self.panel.isKeyWindow)")
  }

  func togglePasteTargetPin(for displayedApplication: NSRunningApplication?) {
    guard appState.inputPanel.isEditing else { return }
    foregroundApplications.togglePasteTargetPin(for: displayedApplication)
  }

  @discardableResult
  func confirm() -> Task<Void, Never>? {
    guard appState.inputPanel.isEditing else { return nil }
    guard let target = foregroundApplications.pasteTargetAtConfirm() else {
      if appState.advanceInputPanel(.noTarget) != nil {
        appState.errorMessage = String(localized: "No paste target application")
      }
      return nil
    }
    let action = InputPanelState.Action.confirm(
      id: UUID(), target: target, script: appState.settings.script.autoRunScript,
      speechTarget: voiceCoordinator.currentVoiceTarget)
    guard case .stopping(let attempt) = appState.advanceInputPanel(action) else { return nil }
    appState.errorMessage = nil
    appState.discardScriptUndo()
    if let textView, textView.hasMarkedText() {
      textView.commitMarkedTextIfNeeded()
      appState.setInputText(textView.finalizedString)
    }
    textView?.isEditable = false
    replacementService.clearPreviews()
    voiceCoordinator.prepareForPanelStop(retainPreview: attempt.script != nil)

    return Task.immediate { @MainActor in
      await completeConfirmation(attempt)
    }
  }

  private func completeConfirmation(_ attempt: InputPanelState.Confirmation) async {
    await voiceCoordinator.stopEngine()
    guard appState.advanceInputPanel(.finishConfirmStop(attempt.id)) != nil else { return }
    voiceCoordinator.finalizeRemainingVolatile()

    let rawText: String
    if let textView, !textView.finalizedString.isEmpty {
      rawText = textView.finalizedString
    } else {
      rawText = appState.inputText
    }
    let input: String
    if let preserved = attempt.editor.preservedConfirmationInput, rawText.utf8.elementsEqual(preserved.utf8) {
      input = preserved
    } else {
      let replacedText = appState.settings.replacement.isAutoReplacementEnabled
        ? replacementService.applyRules(to: rawText) : rawText
      input = replacedText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    switch appState.advanceInputPanel(.collect(attempt.id, input)) {
    case .closed:
      paster.restoreClipboard()
      resetStateAndHidePanel()
    case .auto(let job):
      await applyAutoRunScript(job, stoppedPromptSpeech: voiceCoordinator.takeStoppedPromptSpeech())
    case .pasting(let paste):
      await pasteAndRecord(paste)
    default:
      break
    }
  }

  private func resetStateAndHidePanel() {
    voiceCoordinator.resetState()
    lifecycleManager.clearState()
    lifecycleManager.hide()
  }

  private func applyAutoRunScript(_ job: InputPanelState.Auto, stoppedPromptSpeech: String?) async {
    appState.setInputText(job.input)
    textView?.replaceText(job.input)

    do {
      let output = try await scriptService.runAutoScript(job.script, on: job.input)
      guard case .pasting(let paste) = appState.advanceInputPanel(
        .finishAuto(job.id, output: output)
      ) else { return }
      scriptService.releaseExecution()
      await pasteAndRecord(paste)
    } catch {
      guard case .editing = appState.advanceInputPanel(
        .finishAuto(job.id, output: nil)
      ) else { return }
      scriptService.releaseExecution()
      textView?.isEditable = true
      if appState.promptScript != nil {
        appState.promptText += stoppedPromptSpeech ?? appState.volatilePromptText
        appState.volatilePromptText = ""
      }
      appState.reportOperationFailure(
        scriptService.scriptErrorMessage(for: error, script: job.script))
      if appState.settings.voiceInput.isVoiceInputEnabled {
        voiceCoordinator.resumeAfterScript()
      } else {
        voiceCoordinator.finishScriptSpeech()
      }
    }
  }

  private func pasteAndRecord(_ paste: InputPanelState.Paste) async {
    appState.retainLastContent(paste.output)
    resetStateAndHidePanel()

    do {
      try await paster.paste(
        text: paste.output, to: paste.target,
        pasteDelay: appState.settings.paste.pasteDelay)
      let destination = appState.advanceInputPanel(.finishPaste(paste.id, succeeded: true))
      guard destination != nil else { return }
      if !paste.output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        historyStore.add(text: paste.output, settings: appState.settings.history)
      }
      logger.info("Paste completed successfully")
      if case .deferredOpen = destination { showPanel() }
    } catch {
      guard case .editing(let editor) = appState.advanceInputPanel(
        .finishPaste(paste.id, succeeded: false)
      ) else { return }
      paster.restoreClipboard()
      guard !isQuitting else { return }
      let input = editor.preservedConfirmationInput ?? paste.output
      appState.setInputText(input)
      appState.reportOperationFailure(errorMessage(for: error))
      let voiceEnabled = appState.settings.voiceInput.isVoiceInputEnabled
      lifecycleManager.revealPanel()
      if voiceEnabled { voiceCoordinator.prepareForShow() }
      clearTextView(in: editor.round, startEngine: voiceEnabled)
      logger.error("Paste failed: \(error)")
    }
  }

  func cancelEntirePanel() {
    cancelPrompt()
    cancel()
  }

  func finishBeforeQuit() async {
    isQuitting = true
    if appState.isInputPanelVisible { cancelEntirePanel() }
    await lifecycleManager.finishRestoringVolume()
  }

  func cancel() {
    switch appState.advanceInputPanel(.escape) {
    case .editing:
      scriptService.clearPromptText()
      voiceCoordinator.didClosePrompt()
    case .closed:
      appState.retainLastContent(textView?.string ?? appState.inputText)
      scriptService.cancelExecution()
      voiceCoordinator.cancelEngine()
      paster.restoreClipboard()
      replacementService.clearPreviews()
      resetStateAndHidePanel()
      logger.info("Panel cancelled and hidden")
    default:
      break
    }
  }

  func changeRecognition(_ change: InputPanelState.RecognitionChange) async {
    guard await applyRecognitionChange(change) else { return }
    await panelLanguages.refresh(voiceInput: appState.settings.voiceInput) { corrected in
      _ = await applyRecognitionChange(.language(corrected))
    }
  }

  @discardableResult
  private func applyRecognitionChange(_ change: InputPanelState.RecognitionChange) async -> Bool {
    let voiceInput = appState.settings.voiceInput
    let changesEngine =
      switch change {
      case .enabled(let enabled):
        enabled != voiceInput.isVoiceInputEnabled
      case .language(let identifier):
        voiceInput.isVoiceInputEnabled
          && SpeechLocale.normalizationKey(identifier)
            != SpeechLocale.normalizationKey(voiceInput.speechAnalyzerLocale)
      }
    guard appState.changeRecognition(change) else { return false }
    if appState.inputPanel.isEditing, changesEngine {
      if case .enabled(let enabled) = change {
        lifecycleManager.setVoiceInputEnabled(enabled)
      }
      if voiceInput.isVoiceInputEnabled {
        await voiceCoordinator.switchEngine()
      } else {
        await voiceCoordinator.disableEngine()
      }
    }
    return true
  }

  func selectLanguage(_ identifier: String) async {
    guard
      SpeechLocale.normalizationKey(identifier)
        != SpeechLocale.normalizationKey(appState.settings.voiceInput.speechAnalyzerLocale)
    else { return }
    await changeRecognition(.language(identifier))
  }

  private func cycleLanguage() async {
    guard appState.inputPanel.isEditing else { return }
    guard let next = panelLanguages.manager.nextSelection(
      currentSelection: appState.settings.voiceInput.speechAnalyzerLocale, items: panelLanguages.locales
    ) else { return }
    await selectLanguage(next)
  }

  func toggleVoiceInput() async {
    guard appState.inputPanel.isEditing else { return }
    await changeRecognition(.enabled(!appState.settings.voiceInput.isVoiceInputEnabled))
  }

  func handleTextChanged(_ text: String) {
    guard appState.advanceInputPanel(.discardPreservedConfirmationInput(ifChangedTo: nil)) != nil else { return }
    if let textView, !textView.hasMarkedText() {
      appState.setInputText(text)
    } else if textView?.hasMarkedText() == true {
      appState.discardScriptUndo()
    }
    appState.clearEditingError()
    replacementService.handleInput()
    voiceCoordinator.handleTextChanged()
  }

  private func handlePromptEdited(_ text: String) {
    guard appState.inputPanel.isEditing, appState.promptScript != nil else { return }
    voiceCoordinator.handlePromptEdit(text)
  }

  func cancelPrompt() {
    if scriptService.cancelPrompt() {
      voiceCoordinator.didClosePrompt()
    }
  }

  func undoLastScript() {
    scriptService.undoLastScript()
  }

  private func configureContentView() {
    let hostingView = NSHostingView(
      rootView: InputPanelContent(
        appState: appState,
        foregroundApplications: foregroundApplications,
        languages: panelLanguages,
        onSelectLanguage: { [weak self] identifier in
          await self?.selectLanguage(identifier)
        },
        onExecuteScript: { [weak self] script in
          await self?.scriptService.execute(script)
        },
        onConfirm: { [weak self] in
          self?.confirm()
        },
        onTogglePasteTargetPin: { [weak self] application in
          self?.togglePasteTargetPin(for: application)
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
        onPromptEdited: { [weak self] text in
          self?.handlePromptEdited(text)
        },
        onAddReplacementRule: { [weak self] rule in
          self?.replacementService.addRule(rule)
        },
        onTextChanged: { [weak self] text in
          self?.handleTextChanged(text)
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
          self?.restoreTextEditorFocusAfterPrompt()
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
    panel.onEscape = { [weak self] in self?.cancel() }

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
        self.appState.inputPanel.isEditing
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
        self.appState.inputPanel.isEditing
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
    view.acceptsEdit = { [weak self] action in
      self?.appState.advanceInputPanel(action) != nil
    }
    view.onDisplayTextChanged = { [weak self, weak view] in
      guard let self, let view else { return }
      self.appState.advanceInputPanel(.discardPreservedConfirmationInput(ifChangedTo: view.finalizedString))
      self.replacementService.refreshCandidates()
    }
    view.onCursorMoved = { [weak self] position, didMove in
      guard let self, self.appState.inputPanel.isEditing else { return }
      self.voiceCoordinator.handleCursorMoved(position, didMove: didMove)
    }
    view.onVolatileFinalized = { [weak self] in
      self?.voiceCoordinator.recordLocalFinalization()
    }
    view.onMarkedTextChanged = { [weak self, weak view] hasMarkedText in
      guard let self, self.textView === view else { return }
      self.appState.hasMarkedInputText = hasMarkedText
    }
    view.onCompositionEnded = { [weak self, weak view] in
      guard let self, self.textView === view else { return }
      self.appState.hasMarkedInputText = false
    }
    view.onUnchangedCompositionCommitted = { [weak self, weak view] in
      guard let self, let view, self.textView === view else { return }
      self.handleUnchangedCompositionCommit(in: view)
    }
  }

  private func handleUnchangedCompositionCommit(in view: VoiceInputTextView) {
    guard !view.hasMarkedText(), appState.advanceInputPanel(.edit) != nil else { return }
    appState.setInputText(view.string)
    replacementService.clearPreviews()
    replacementService.handleInput()
  }

  private func restoreTextEditorFocusAfterPrompt() {
    guard case .editing(let editor) = appState.inputPanel else { return }
    let roundID = editor.round.id
    // SwiftUI can clear the field editor's focus after this change callback returns.
    Task { [weak self] in
      guard let self, case .editing(let current) = self.appState.inputPanel,
        current.round.id == roundID, self.appState.promptScript == nil,
        self.panel.isVisible, let textView = self.textView, textView.isEditable
      else { return }
      textView.makeFirstResponder(in: self.panel)
    }
  }

  private func clearTextView(in round: InputPanelState.Round, startEngine: Bool) {
    if textView?.window != nil {
      resetTextViewContent(in: round, startEngine: startEngine)
    } else {
      // Right after makeKeyAndOrderFront the SwiftUI layout may not be done
      // and textView.window is nil; retry one runloop cycle later.
      Task { [weak self] in
        self?.resetTextViewContent(in: round, startEngine: startEngine)
      }
    }
  }

  private func resetTextViewContent(in round: InputPanelState.Round, startEngine: Bool) {
    guard let textView, case .editing(let current) = appState.inputPanel, current.round.id == round.id else { return }
    textView.isEditable = true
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
      Self.pastePermissionMessage(for: ProcessInfo.processInfo.operatingSystemVersion)
    case ClipboardPasterError.targetAppTerminated:
      String(localized: "Paste target application has been terminated.")
    case ClipboardPasterError.targetAppNotFrontmost:
      String(localized: "Could not confirm that the paste target application is in front.")
    case ClipboardPasterError.failedToCreateCGEvent:
      String(localized: "Failed to simulate paste keystroke.")
    case ClipboardPasterError.failedToWriteClipboard:
      String(localized: "Could not write the text to the clipboard.")
    default:
      String(describing: error)
    }
  }

  static func pastePermissionMessage(for version: OperatingSystemVersion) -> String {
    if (version.majorVersion, version.minorVersion) >= (27, 3) {
      return String(localized: "PastePermission.systemProtectionOverride")
    }
    return String(
      localized:
        "Enable Koecho in System Settings > Privacy & Security > Accessibility, then retry. If it is already enabled, remove and add the current Koecho again. Restart Koecho only if the permission still does not take effect."
    )
  }

}
