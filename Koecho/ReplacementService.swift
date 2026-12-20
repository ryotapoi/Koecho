import AppKit
import KoechoCore
import KoechoPlatform

@MainActor
final class ReplacementService {
  var textView: (any TextViewOperating)?

  private let appState: AppState
  private let voiceCoordinator: VoiceInputCoordinator

  init(
    appState: AppState,
    voiceCoordinator: VoiceInputCoordinator
  ) {
    self.appState = appState
    self.voiceCoordinator = voiceCoordinator
  }

  func applyOrPreview() {
    guard appState.inputPanel.isEditing
    else { return }
    let rules = appState.settings.replacement.replacementRules
    guard !rules.isEmpty else {
      clearPreviews()
      return
    }

    if let textView, textView.volatileRange != nil {
      textView.clearReplacementPreviews()
    } else if let textView, textView.hasMarkedText() {
      showPreview(rules: rules)
    } else {
      applyNow(rules: rules)
    }
  }

  /// Ordinary input honors Auto-replace. Manual operations use current candidates.
  func handleInput() {
    if appState.settings.replacement.isAutoReplacementEnabled {
      applyOrPreview()
    } else {
      refreshCandidates()
    }
  }

  func refreshCandidates() {
    guard let textView else { return }
    guard appState.inputPanel.isEditing,
      textView.volatileRange == nil
    else {
      clearPreviews()
      return
    }
    let rules = appState.settings.replacement.replacementRules
    if appState.settings.replacement.isAutoReplacementEnabled {
      if textView.hasMarkedText() { showPreview(rules: rules) }
      else { clearPreviews() }
      return
    }
    let text = textView.string
    let matches = findReplacementCandidates(rules, in: text)
    if textView.hasMarkedText() {
      textView.showReplacementPreviews(matches)
    } else {
      showCandidates(matches, in: text, rules: rules)
    }
  }

  private func showCandidates(_ matches: [ReplacementMatch], in text: String, rules: [ReplacementRule]) {
    textView?.showReplacementCandidates(matches, rules: rules) { [weak self] match in
      guard let self else { return }
      guard !self.appState.settings.replacement.isAutoReplacementEnabled else {
        self.refreshCandidates()
        return
      }
      self.replaceOccurrences(match, in: text, rules: rules)
    }
  }

  func replaceSelection() {
    guard let textView else { return }
    let text = textView.string
    let rules = appState.settings.replacement.replacementRules
    let candidates = findReplacementCandidates(rules, in: text)
    let targets = if let target = textView.navigatedReplacementTarget(rules: rules), candidates.contains(target) {
      [target]
    } else {
      replacementTargets(candidates, selection: UTF16Range(utf16NSRange: textView.selectedRange()))
    }
    replaceOccurrences(targets, in: text, rules: rules)
  }

  func navigateCandidates(_ direction: ReplacementNavigationDirection) {
    guard let textView, appState.inputPanel.isEditing,
      !appState.settings.replacement.isAutoReplacementEnabled,
      !textView.hasMarkedText(), textView.volatileRange == nil,
      textView.string == appState.inputText
    else { return }
    let rules = appState.settings.replacement.replacementRules
    let text = textView.string
    let candidates = findReplacementCandidates(rules, in: text)
    guard let target = replacementNavigationTarget(
      candidates, selection: UTF16Range(utf16NSRange: textView.selectedRange()),
      currentTarget: textView.navigatedReplacementTarget(rules: rules), direction: direction)
    else { return }
    showCandidates(candidates, in: text, rules: rules)
    textView.moveCaret(to: target, rules: rules)
  }

  func replaceAll() {
    guard let textView else { return }
    let text = textView.string
    let rules = appState.settings.replacement.replacementRules
    replaceOccurrences(findReplacementCandidates(rules, in: text), in: text, rules: rules)
  }

  private func replaceOccurrences(_ matches: [ReplacementMatch], in text: String, rules: [ReplacementRule]) {
    guard let textView,
      appState.promptScript == nil,
      appState.advanceInputPanel(.edit) != nil,
      !textView.hasMarkedText(), textView.volatileRange == nil,
      textView.string == text, appState.inputText == text,
      appState.settings.replacement.replacementRules == rules
    else {
      refreshCandidates()
      return
    }
    guard !matches.isEmpty else { return }
    let currentCandidates = findReplacementCandidates(rules, in: text)
    guard matches.allSatisfy({ currentCandidates.contains($0) }) else {
      refreshCandidates()
      return
    }
    let application = ReplacementApplication(matches, to: text)
    let selection = UTF16Range(utf16NSRange: textView.selectedRange())
    let start = application.mapInsertionPoint(selection.location)
    let end = application.mapInsertionPoint(selection.upperBound)
    let voicePoint = application.mapInsertionPoint(voiceCoordinator.voiceInsertionPoint)
    voiceCoordinator.moveVoiceInsertionPoint(to: voicePoint, in: application.text)
    appState.setInputText(application.text)
    appState.errorMessage = nil
    textView.replaceText(
      application.text,
      selecting: UTF16Range(location: start, length: end - start).nsRange,
      applying: .manual(matches))
    refreshCandidates()
  }

  private func applyNow(rules: [ReplacementRule]) {
    textView?.clearReplacementPreviews()
    let currentText = appState.inputText
    let application = applyReplacementRules(
      rules, to: currentText, insertionPoint: voiceCoordinator.voiceInsertionPoint)
    let result = application.text
    if !result.utf16.elementsEqual(currentText.utf16) {
      let voiceInsertionPoint = application.insertionPoint
      voiceCoordinator.moveVoiceInsertionPoint(to: voiceInsertionPoint, in: result)

      appState.setInputText(result)
      appState.errorMessage = nil
      textView?.replaceText(
        result, selecting: NSRange(location: voiceInsertionPoint, length: 0), applying: .automatic(application.edits))
    }
    refreshCandidates()
  }

  func applyRules(to text: String) -> String {
    let rules = appState.settings.replacement.replacementRules
    guard !rules.isEmpty else { return text }
    return applyReplacementRules(rules, to: text)
  }

  func clearPreviews() {
    textView?.clearReplacementPreviews()
  }

  func addRule(_ rule: ReplacementRule) {
    guard appState.inputPanel.isEditing else { return }
    guard appState.settings.replacement.addReplacementRule(rule) else { return }
    appState.pendingReplacementPattern = nil
    handleInput()
  }

  private func showPreview(rules: [ReplacementRule]) {
    let currentText = textView?.string ?? ""
    guard !currentText.isEmpty else {
      textView?.clearReplacementPreviews()
      return
    }
    let matches = findReplacementMatches(rules, in: currentText)
    if matches.isEmpty {
      textView?.clearReplacementPreviews()
    } else {
      textView?.showReplacementPreviews(matches)
    }
  }
}
