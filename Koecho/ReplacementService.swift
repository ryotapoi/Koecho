import AppKit
import KoechoCore
import KoechoPlatform

@MainActor
final class ReplacementService {
  var textView: (any TextViewOperating)?

  private let appState: AppState
  private let voiceCoordinator: VoiceInputCoordinator
  private let findCandidates: ([ReplacementRule], String) -> [ReplacementMatch]

  init(
    appState: AppState,
    voiceCoordinator: VoiceInputCoordinator,
    findCandidates: @escaping ([ReplacementRule], String) -> [ReplacementMatch] =
      findReplacementCandidates
  ) {
    self.appState = appState
    self.voiceCoordinator = voiceCoordinator
    self.findCandidates = findCandidates
  }

  func applyOrPreview() {
    guard appState.inputPanel.isEditing
    else { return }
    let rules = appState.settings.replacement.replacementRules
    guard !rules.isEmpty, textView?.volatileRange == nil, textView?.hasMarkedText() != true
    else {
      clearPreviews()
      return
    }
    applyNow(rules: rules)
  }

  func handleInput() {
    if appState.settings.replacement.isAutoReplacementEnabled {
      applyOrPreview()
    } else {
      refreshCandidates()
    }
  }

  func refreshCandidates() {
    guard let textView else { return }
    guard appState.inputPanel.isEditing, !appState.settings.replacement.isAutoReplacementEnabled,
      !textView.hasMarkedText(), textView.volatileRange == nil
    else {
      clearPreviews()
      return
    }
    let rules = appState.settings.replacement.replacementRules
    let text = textView.string
    let matches = findCandidates(rules, text)
    showCandidates(matches, in: text, rules: rules)
  }

  private func showCandidates(_ matches: [ReplacementMatch], in text: String, rules: [ReplacementRule]) {
    textView?.showReplacementCandidates(matches, rules: rules) { [weak self] targets in
      guard let self else { return }
      guard !self.appState.settings.replacement.isAutoReplacementEnabled,
        targets.allSatisfy({ matches.contains($0) })
      else {
        self.refreshCandidates()
        return
      }
      self.replaceOccurrences(targets, in: text, rules: rules)
    }
  }

  func replaceSelection() {
    guard let textView else { return }
    let text = textView.string
    let rules = appState.settings.replacement.replacementRules
    let candidates = findCandidates(rules, text)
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
    let candidates = findCandidates(rules, text)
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
    replaceOccurrences(findCandidates(rules, text), in: text, rules: rules)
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
    let application = ReplacementApplication(matches, to: text)
    let selection = UTF16Range(utf16NSRange: textView.selectedRange())
    let start = application.mapInsertionPoint(selection.location)
    let end = application.mapInsertionPoint(selection.upperBound)
    let voicePoint = application.mapInsertionPoint(voiceCoordinator.voiceInsertionPoint)
    voiceCoordinator.moveVoiceInsertionPoint(to: voicePoint, in: application.text)
    appState.setInputText(application.text)
    textView.replaceText(
      application.text,
      selecting: UTF16Range(location: start, length: end - start).nsRange,
      applying: .manual(matches))
    voiceCoordinator.handleReplacementEdit()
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
      voiceCoordinator.clearEditingError()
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
}
