import AppKit
import KoechoCore
import KoechoPlatform
import SwiftUI

struct InputPanelContent: View {
  private let cornerRadius: CGFloat = 20

  @Bindable var appState: AppState
  var foregroundApplications: ForegroundApplications?
  var languages = InputPanelLanguages()
  var onSelectLanguage: (String) async -> Void = { _ in }
  var onExecuteScript: (Script) async -> Void
  var onConfirm: () -> Void
  var onTogglePasteTargetPin: (NSRunningApplication?) -> Void = { _ in }
  var onSwitchEngine: () async -> Void
  var onCancelPrompt: () -> Void
  var onUndoScript: () -> Void = {}
  var onPromptFocused: () -> Void = {}
  var onPromptEdited: (String) -> Void = { _ in }
  var onAddReplacementRule: (ReplacementRule) -> Void = { _ in }
  var onTextChanged: (String) -> Void = { _ in }
  var onRefreshReplacementCandidates: () -> Void = {}
  var onTextViewCreated: (VoiceInputTextView) -> Void = { _ in }
  var onFocusTextEditor: () -> Void = {}

  @FocusState private var isPromptFocused: Bool

  private var hasPromptScript: Bool {
    appState.promptScript != nil
  }

  private var showsVoicePreparation: Bool {
    switch appState.voiceReadiness {
    case .off, .ready: false
    case .preparing: true
    case .restarting: !hasPromptScript && appState.inputText.isEmpty && !appState.hasMarkedInputText
    }
  }

  var displayedPasteTarget: NSRunningApplication? {
    appState.inputPanel.confirmationTarget ?? foregroundApplications?.displayedPasteTarget
  }

  func toolbar(availableWidth: CGFloat) -> InputPanelToolbar {
    InputPanelToolbar(
      availableWidth: availableWidth,
      isVoiceInputEnabled: appState.settings.voiceInput.isVoiceInputEnabled,
      isAwaitingFirstSound: showsVoicePreparation,
      panelActions: appState.panelActions,
      languages: languages,
      selectedLanguage: appState.settings.voiceInput.speechAnalyzerLocale,
      onSelectLanguage: onSelectLanguage,
      scriptSettings: appState.settings.script,
      onSelectAutoScript: appState.selectAutoRunScript,
      hasPromptScript: hasPromptScript,
      hotkeyConfig: appState.settings.hotkey.hotkeyConfig,
      pasteTarget: displayedPasteTarget,
      isPasteTargetPinned: foregroundApplications?.isPasteTargetPinned ?? false,
      onTogglePasteTargetPin: onTogglePasteTargetPin,
      onSwitchEngine: onSwitchEngine,
      onUndoScript: onUndoScript,
      onConfirm: onConfirm
    )
  }

  var body: some View {
    let panelActions = appState.panelActions
    GeometryReader { geometry in
      ScrollView(.vertical) {
        VStack(spacing: 0) {
          VStack(spacing: 8) {
            inputEditor
              .frame(minHeight: 40, maxHeight: .infinity)
            promptInput(panelActions: panelActions)
            statusMessage
            scriptStrip(panelActions: panelActions)
          }
          .padding(.leading, 4)
          .padding(.trailing, 4)
          .padding(.top, 0)
          .padding(.bottom, 8)

          toolbar(availableWidth: geometry.size.width)
          .opacity(hasPromptScript ? 0.45 : 1.0)
        }
        .frame(minHeight: geometry.size.height)
      }
      .scrollBounceBehavior(.basedOnSize)
    }
    .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
    .background {
      RoundedRectangle(cornerRadius: cornerRadius)
        .fill(.ultraThinMaterial)
        .ignoresSafeArea(.container, edges: .top)
    }
    .overlay {
      RoundedRectangle(cornerRadius: cornerRadius)
        .strokeBorder(.white.opacity(0.35), lineWidth: 1)
        .ignoresSafeArea(.container, edges: .top)
    }
    .shadow(color: .black.opacity(0.18), radius: 24, y: 14)
    .onChange(of: appState.promptScript) {
      if appState.promptScript != nil {
        isPromptFocused = true
        onPromptFocused()
      } else {
        isPromptFocused = false
        onFocusTextEditor()
      }
    }
  }

  private var inputEditor: some View {
    ZStack(alignment: .topLeading) {
      VoiceInputTextEditor(
        text: appState.inputText,
        placeholder: readinessMessage,
        isDisabled: !appState.inputPanel.isEditing || hasPromptScript,
        replacementRules: appState.settings.replacement.replacementRules,
        isAutoReplacementEnabled: appState.settings.replacement.isAutoReplacementEnabled,
        onRefreshReplacementCandidates: onRefreshReplacementCandidates,
        onTextChanged: onTextChanged,
        onAddReplacementRule: { pattern in
          guard appState.inputPanel.isEditing else { return }
          appState.pendingReplacementPattern = pattern
        },
        onViewCreated: onTextViewCreated
      )
      .opacity(inputEditorOpacity)
      .allowsHitTesting(!hasPromptScript)
      .frame(maxHeight: .infinity)
      .popover(
        isPresented: Binding(
          get: { appState.pendingReplacementPattern != nil },
          set: { if !$0 { appState.pendingReplacementPattern = nil } }
        )
      ) {
        if let pattern = appState.pendingReplacementPattern {
          AddReplacementRuleView(
            pattern: pattern,
            isAddDisabled: !appState.inputPanel.isEditing,
            isReplacementRulesProtected: appState.settings.replacement.isReplacementRulesProtected,
            onAdd: { rule in
              onAddReplacementRule(rule)
            },
            onCancel: {
              appState.pendingReplacementPattern = nil
            }
          )
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }

  @ViewBuilder
  private func promptInput(panelActions: InputPanelState.AvailableActions) -> some View {
    if let promptScript = appState.promptScript {
      PromptInputView(
        promptText: appState.promptText,
        volatilePromptText: appState.volatilePromptText,
        showsHearingDots: appState.showsPromptHearingDots,
        promptScript: promptScript,
        panelActions: panelActions,
        onExecuteScript: {
          guard !appState.panelActions.promptSubmissionDisabled else { return }
          Task { await onExecuteScript(promptScript) }
        },
        onCancelPrompt: onCancelPrompt,
        onPromptEdited: onPromptEdited,
        isFocused: $isPromptFocused
      )
    }
  }

  @ViewBuilder
  private var statusMessage: some View {
    if let status = appState.voiceEngineStatus {
      HStack(spacing: 4) {
        ProgressView()
          .controlSize(.small)
        Text(status)
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }

    if let message = appState.errorMessage ?? appState.voiceInputNotice {
      Text(message)
        .font(.caption)
        .foregroundStyle(.red)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  private func scriptStrip(panelActions: InputPanelState.AvailableActions) -> some View {
    InputPanelScriptStrip(
      scripts: appState.settings.script.scripts,
      selectedScript: appState.promptScript,
      panelActions: panelActions,
      onExecuteScript: onExecuteScript,
      onReorderScripts: appState.settings.script.moveScripts(ids:before:)
    )
    .disabled(panelActions.scriptStripDisabled)
    .opacity(hasPromptScript ? 0.45 : 1.0)
  }

  private var readinessMessage: String? {
    guard !hasPromptScript else { return nil }
    return switch appState.voiceReadiness {
    case .off: nil
    case .preparing, .restarting: String(localized: "Preparing…")
    case .ready: String(localized: "Listening…")
    }
  }

  private var inputEditorOpacity: Double {
    if hasPromptScript {
      return 0.38
    }
    return appState.voiceEngineStatus != nil ? 0.5 : 1.0
  }
}

#Preview("With Text") {
  let defaults = UserDefaults(suiteName: "preview-panel-withText")!
  let settings = KoechoCore.Settings(defaults: defaults)
  settings.voiceInput.isVoiceInputEnabled = true
  let appState = AppState(settings: settings)
  appState.advanceInputPanel(.openWithHotkey(UUID()))
  appState.setInputText("Hello, this is a voice transcription.")
  return InputPanelContent(
    appState: appState,
    onExecuteScript: { _ in },
    onConfirm: {},
    onSwitchEngine: {},
    onCancelPrompt: {}
  )
  .frame(width: 320, height: 240)
}

#Preview("Empty") {
  let defaults = UserDefaults(suiteName: "preview-panel-empty")!
  let settings = KoechoCore.Settings(defaults: defaults)
  settings.voiceInput.isVoiceInputEnabled = true
  let appState = AppState(settings: settings)
  appState.advanceInputPanel(.openWithHotkey(UUID()))
  return InputPanelContent(
    appState: appState,
    onExecuteScript: { _ in },
    onConfirm: {},
    onSwitchEngine: {},
    onCancelPrompt: {}
  )
  .frame(width: 320, height: 240)
}

#Preview("Awaiting First Sound") {
  let defaults = UserDefaults(suiteName: "preview-panel-awaiting-first-sound")!
  let settings = KoechoCore.Settings(defaults: defaults)
  settings.voiceInput.isVoiceInputEnabled = true
  let appState = AppState(settings: settings)
  appState.advanceInputPanel(.openWithHotkey(UUID()))
  appState.voiceReadiness = .preparing
  return InputPanelContent(
    appState: appState, onExecuteScript: { _ in }, onConfirm: {},
    onSwitchEngine: {}, onCancelPrompt: {}
  )
  .frame(width: 320, height: 240)
}

#Preview("Minimum — All Actions") {
  let defaults = UserDefaults(suiteName: "preview-panel-minimum-actions")!
  let settings = KoechoCore.Settings(defaults: defaults)
  settings.voiceInput.isVoiceInputEnabled = false
  settings.replacement.replacementRules = [ReplacementRule(patterns: ["test"], replacement: "Test")]
  settings.replacement.isAutoReplacementEnabled = false
  let format = Script(name: "Format", scriptPath: "format.sh")
  let prompt = Script(name: "AI Rewrite", scriptPath: "ai.sh", requiresPrompt: true)
  settings.script.scripts = [format, prompt]
  settings.script.autoRunScriptId = format.id
  let appState = AppState(settings: settings)
  appState.advanceInputPanel(.openWithHotkey(UUID()))
  appState.setInputText("Edit this text in the small panel.")
  appState.offerScriptUndo(restoring: "Original text")
  return InputPanelContent(
    appState: appState,
    onExecuteScript: { _ in },
    onConfirm: {},
    onSwitchEngine: {},
    onCancelPrompt: {}
  )
  .frame(width: 320, height: 180)
}

#Preview("Minimum — Prompt and Status") {
  let defaults = UserDefaults(suiteName: "preview-panel-minimum-prompt")!
  let settings = KoechoCore.Settings(defaults: defaults)
  settings.voiceInput.isVoiceInputEnabled = false
  settings.replacement.replacementRules = [ReplacementRule(patterns: ["test"], replacement: "Test")]
  settings.replacement.isAutoReplacementEnabled = false
  let format = Script(name: "Format", scriptPath: "format.sh")
  let prompt = Script(name: "AI Rewrite", scriptPath: "ai.sh", requiresPrompt: true)
  settings.script.scripts = [format, prompt]
  settings.script.autoRunScriptId = format.id
  let appState = AppState(settings: settings)
  appState.advanceInputPanel(.openWithHotkey(UUID()))
  appState.setInputText("Edit this text in the small panel.")
  appState.offerScriptUndo(restoring: "Original text")
  appState.advanceInputPanel(.showPrompt(prompt))
  appState.voiceEngineStatus = "Preparing voice input…"
  appState.errorMessage = "An example error with enough text to wrap in the minimum panel."
  return InputPanelContent(
    appState: appState,
    onExecuteScript: { _ in },
    onConfirm: {},
    onSwitchEngine: {},
    onCancelPrompt: {}
  )
  .frame(width: 320, height: 180)
}

#Preview("Microphone Fallback") {
  let defaults = UserDefaults(suiteName: "preview-panel-microphone-fallback")!
  let settings = KoechoCore.Settings(defaults: defaults)
  settings.voiceInput.isVoiceInputEnabled = true
  let appState = AppState(settings: settings)
  appState.advanceInputPanel(.openWithHotkey(UUID()))
  appState.voiceInputNotice = String(
    localized: "Selected microphone unavailable. Using the system default microphone.")
  return InputPanelContent(
    appState: appState, onExecuteScript: { _ in }, onConfirm: {},
    onSwitchEngine: {}, onCancelPrompt: {}
  )
  .frame(width: 320, height: 240)
}
