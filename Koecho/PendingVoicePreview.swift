import Foundation
import KoechoCore

struct PendingVoicePreview {
  private enum Edit {
    case automatic(AppliedReplacementRule)
    case user(ReplacementMatch)
  }

  private enum Origin {
    case original
    case automatic(text: String, voiceRange: NSRange, edits: [Edit])
    case userEdited
    case userDeleted
  }

  private var displayedVoiceRange: NSRange
  private var origin = Origin.original

  var isDeleted: Bool {
    if case .userDeleted = origin { return true }
    return false
  }

  init(range: NSRange) {
    displayedVoiceRange = range
  }

  mutating func applyUserEdit(_ edit: ReplacementMatch) {
    guard !isDeleted else { return }
    let editsVoice = affectsVoice(edit.range)
    let hadDisplayedVoice = displayedVoiceRange.length > 0
    updateDisplayedVoiceRange(for: edit)
    if editsVoice {
      origin = hadDisplayedVoice && displayedVoiceRange.length == 0 ? .userDeleted : .userEdited
    } else if case .automatic(let text, let range, var edits) = origin {
      edits.append(.user(edit))
      origin = .automatic(text: text, voiceRange: range, edits: edits)
    }
  }

  mutating func applyAutomaticReplacements(_ rules: [AppliedReplacementRule], in text: String) {
    guard !rules.isEmpty, !isDeleted else { return }
    let previousRange = displayedVoiceRange
    for rule in rules {
      for edit in rule.matches.reversed() { updateDisplayedVoiceRange(for: edit) }
    }
    switch origin {
    case .original:
      origin = .automatic(text: text, voiceRange: previousRange, edits: rules.map(Edit.automatic))
    case .automatic(let original, let range, let edits):
      origin = .automatic(text: original, voiceRange: range, edits: edits + rules.map(Edit.automatic))
    case .userEdited, .userDeleted:
      break
    }
  }

  private func affectsVoice(_ range: NSRange) -> Bool {
    NSMaxRange(range) > displayedVoiceRange.location && range.location < NSMaxRange(displayedVoiceRange)
  }

  private mutating func updateDisplayedVoiceRange(for edit: ReplacementMatch) {
    let delta = edit.replacement.utf16.count - edit.range.length
    if affectsVoice(edit.range) {
      displayedVoiceRange = NSUnionRange(displayedVoiceRange, edit.range)
      displayedVoiceRange.length += delta
    } else if NSMaxRange(edit.range) <= displayedVoiceRange.location {
      displayedVoiceRange.location += delta
    }
  }

  func sourceForConfirmation(
    with final: String, in displayed: String, reapplyingAutoReplacement: Bool
  ) -> (text: String?, range: NSRange)? {
    let originalText: String
    let originalRange: NSRange
    let edits: [Edit]
    switch origin {
    case .original:
      return (nil, displayedVoiceRange)
    case .automatic(let text, let voiceRange, let recordedEdits):
      (originalText, originalRange, edits) = (text, voiceRange, recordedEdits)
    case .userEdited, .userDeleted:
      return nil
    }
    let original = originalText as NSString
    guard NSMaxRange(originalRange) <= original.length else { return nil }
    let preview = original.substring(with: originalRange)
    var confirmation = ConfirmationSource(original: originalText, voice: originalRange, final: final)
    for edit in edits {
      let applied: Bool
      switch edit {
      case .automatic(let rule):
        applied = confirmation.apply(rule, comparingFinalMatches: reapplyingAutoReplacement)
      case .user(let edit):
        applied = confirmation.apply(edit, preservingEdit: true)
      }
      guard applied else { return nil }
    }
    guard confirmation.matchesDisplay(displayed) else { return nil }
    return confirmation.restoringPreview(preview)
  }
}

private struct ConfirmationSource {
  private struct Difference {
    var displayed: NSRange
    var source: NSRange
    let includesVoice: Bool
  }

  private let displayed: NSMutableString
  private let source: NSMutableString
  private let finalSpeech: String
  private var voiceRange: NSRange
  private var differences: [Difference]

  init(original: String, voice: NSRange, final: String) {
    displayed = NSMutableString(string: original)
    source = NSMutableString(string: original)
    finalSpeech = final
    let adjusted = speechWithoutDuplicateLeadingPunctuation(final, in: original as NSString, at: voice.location)
    source.replaceCharacters(in: voice, with: adjusted)
    voiceRange = NSRange(location: voice.location, length: adjusted.utf16.count)
    differences = [Difference(displayed: voice, source: voiceRange, includesVoice: true)]
  }

  mutating func apply(_ rule: AppliedReplacementRule, comparingFinalMatches: Bool) -> Bool {
    let sourceMatches = comparingFinalMatches ? rule.matches(in: source as String) : []
    let matchedBoth = rule.matches.map { match in
      guard let range = sourceRange(ofUnchanged: match.range) else { return false }
      return !comparingFinalMatches || sourceMatches.contains {
        $0.range == range && $0.replacement.utf16.elementsEqual(match.replacement.utf16)
      }
    }
    for (match, matchesInSource) in zip(rule.matches, matchedBoth).reversed() {
      guard apply(match, preservingEdit: matchesInSource) else { return false }
    }
    return true
  }

  mutating func apply(_ edit: ReplacementMatch, preservingEdit: Bool) -> Bool {
    guard edit.range.location >= 0, edit.range.location <= displayed.length,
      edit.range.length >= 0, edit.range.length <= displayed.length - edit.range.location
    else { return false }
    let (before, touched, after) = differences(around: edit.range)
    let touchesVoice = touched.contains(where: \.includesVoice)
    guard !preservingEdit || !touchesVoice else { return false }
    let displayedRange = touched.reduce(edit.range) { NSUnionRange($0, $1.displayed) }
    let priorOffset = before.last.map { NSMaxRange($0.source) - NSMaxRange($0.displayed) } ?? 0
    let sourceRange = NSRange(
      location: displayedRange.location + priorOffset,
      length: touched.reduce(displayedRange.length) { $0 + $1.source.length - $1.displayed.length })
    guard sourceRange.location >= 0, sourceRange.location <= source.length,
      sourceRange.length >= 0, sourceRange.length <= source.length - sourceRange.location
    else { return false }
    let displayedDelta = edit.replacement.utf16.count - edit.range.length

    displayed.replaceCharacters(in: edit.range, with: edit.replacement)
    let displayedAfterEdit = NSRange(location: displayedRange.location, length: displayedRange.length + displayedDelta)
    let replacementDifference: [Difference]
    let sourceDelta: Int
    if preservingEdit {
      let replacement = displayed.substring(with: displayedAfterEdit)
      source.replaceCharacters(in: sourceRange, with: replacement)
      sourceDelta = displayedAfterEdit.length - sourceRange.length
      if NSMaxRange(sourceRange) <= voiceRange.location { voiceRange.location += sourceDelta }
      replacementDifference = []
    } else {
      sourceDelta = 0
      replacementDifference = [Difference(
        displayed: displayedAfterEdit, source: sourceRange, includesVoice: touchesVoice)]
    }
    differences = Array(before) + replacementDifference + after.map { difference in
      var shifted = difference
      shifted.displayed.location += displayedDelta
      shifted.source.location += sourceDelta
      return shifted
    }
    if preservingEdit { adjustSourceSpeechPunctuation() }
    return true
  }

  private mutating func adjustSourceSpeechPunctuation() {
    let adjusted = speechWithoutDuplicateLeadingPunctuation(finalSpeech, in: source, at: voiceRange.location)
    let delta = adjusted.utf16.count - voiceRange.length
    guard delta != 0, let voiceIndex = differences.firstIndex(where: \.includesVoice) else { return }
    source.replaceCharacters(in: voiceRange, with: adjusted)
    voiceRange.length += delta
    differences[voiceIndex].source.length += delta
    for index in differences.indices.dropFirst(voiceIndex + 1) {
      differences[index].source.location += delta
    }
  }

  private func sourceRange(ofUnchanged range: NSRange) -> NSRange? {
    let (before, touched, _) = differences(around: range)
    guard touched.isEmpty else { return nil }
    let offset = before.last.map { NSMaxRange($0.source) - NSMaxRange($0.displayed) } ?? 0
    return NSRange(location: range.location + offset, length: range.length)
  }

  private func differences(around range: NSRange) -> (ArraySlice<Difference>, ArraySlice<Difference>, ArraySlice<Difference>) {
    let firstTouched = differences.firstIndex {
      NSMaxRange($0.displayed) > range.location
        || (range.length == 0 && $0.displayed.length == 0 && $0.displayed.location == range.location)
    } ?? differences.endIndex
    let firstAfter = differences[firstTouched...].firstIndex { $0.displayed.location >= NSMaxRange(range) }
      ?? differences.endIndex
    return (differences[..<firstTouched], differences[firstTouched..<firstAfter], differences[firstAfter...])
  }

  func matchesDisplay(_ body: String) -> Bool {
    (displayed as String).utf16.elementsEqual(body.utf16)
  }

  func restoringPreview(_ preview: String) -> (text: String, range: NSRange)? {
    guard NSMaxRange(voiceRange) <= source.length else { return nil }
    source.replaceCharacters(in: voiceRange, with: preview)
    return (source as String, NSRange(location: voiceRange.location, length: preview.utf16.count))
  }
}

func speechWithoutDuplicateLeadingPunctuation(_ text: String, in body: NSString, at position: Int) -> String {
  guard position > 0, position <= body.length, let first = text.first, first.isPunctuation else { return text }
  let previous = body.substring(with: NSRange(location: position - 1, length: 1))
  return previous == String(first) ? String(text.dropFirst()) : text
}
