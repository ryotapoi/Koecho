import AppKit
import KoechoCore

enum EditorReplacement {
  case automatic([AppliedReplacementRule])
  case manual([ReplacementMatch])
}

@MainActor
protocol TextViewOperating: AnyObject {
  var isEditable: Bool { get set }
  var string: String { get }
  var finalizedString: String { get }
  var volatileRange: NSRange? { get }
  var hasDeletedVoicePreview: Bool { get }
  func hasMarkedText() -> Bool
  func replaceText(_ text: String)
  func replaceText(_ text: String, selecting range: NSRange, applying edits: EditorReplacement?)
  func insertFinalizedText(_ text: String, at position: Int) -> String
  func setVolatileText(_ text: String, at position: Int)
  func clearVolatileText()
  func finalizeVolatileText()
  func retainVolatileTextForConfirmation() -> Int?
  func forgetFinalizedVoicePreview()
  func finalizeSpeechForConfirmation(_ text: String, at insertionPoint: Int, reapplyingAutoReplacement: Bool) -> Int?
  func showReplacementPreviews(_ matches: [ReplacementMatch])
  func showReplacementCandidates(
    _ matches: [ReplacementMatch], rules: [ReplacementRule], onReplace: @escaping ([ReplacementMatch]) -> Void)
  func clearReplacementPreviews()
  func navigatedReplacementTarget(rules: [ReplacementRule]) -> ReplacementMatch?
  func moveCaret(to candidate: ReplacementMatch, rules: [ReplacementRule])
  func makeFirstResponder(in panel: InputPanel)
  func setSelectedRange(_ range: NSRange)
  func selectedRange() -> NSRange
  func scrollRangeToVisible(_ range: NSRange)
}

extension TextViewOperating {
  func replaceText(_ text: String, selecting range: NSRange) {
    replaceText(text, selecting: range, applying: nil)
  }
}
