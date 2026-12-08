import Foundation
import os

private struct ReplacementRuleApplication {
  private let regex: NSRegularExpression
  private let template: String
  private let text: String
  private let range: NSRange

  init?(rule: ReplacementRule, to text: String) {
    guard let regex = buildRegex(for: rule) else { return nil }
    self.regex = regex
    self.template = buildTemplate(for: rule)
    self.text = text
    self.range = NSRange(text.startIndex..., in: text)
  }

  func matches() -> [ReplacementMatch] {
    regex.matches(in: text, range: range).map { match in
      ReplacementMatch(
        range: match.range,
        replacement: regex.replacementString(
          for: match,
          in: text,
          offset: 0,
          template: template
        )
      )
    }
  }

  func replacingMatches() -> String {
    regex.stringByReplacingMatches(in: text, range: range, withTemplate: template)
  }
}

public func applyReplacementRules(_ rules: [ReplacementRule], to text: String) -> String {
  rules.reduce(text) { result, rule in
    ReplacementRuleApplication(rule: rule, to: result)?.replacingMatches() ?? result
  }
}

/// Apply rules in registration order, mapping a UTF-16 insertion point through
/// each intermediate document. A point inside a match retains its relative
/// offset up to the replacement's end; a deletion maps it to the match's start.
/// A point inside a final extended grapheme cluster advances to its end.
/// Edits are returned in application order, right to left within each rule.
public func applyReplacementRules(
  _ rules: [ReplacementRule], to text: String, insertionPoint: Int
) -> (text: String, insertionPoint: Int, edits: [ReplacementMatch]) {
  var result = text
  var point = insertionPoint
  var edits: [ReplacementMatch] = []
  for rule in rules {
    guard let application = ReplacementRuleApplication(rule: rule, to: result) else { continue }
    let matches = application.matches()
    let replacedText = application.replacingMatches()
    if !replacedText.utf16.elementsEqual(result.utf16) {
      let source = result as NSString
      let changedMatches = matches.filter {
        !source.substring(with: $0.range).utf16.elementsEqual($0.replacement.utf16)
      }
      edits.append(contentsOf: changedMatches.reversed())
    }
    for match in matches.reversed() {
      point = mapReplacementPoint(point, through: match)
    }
    result = replacedText
  }
  return (result, characterBoundary(atOrAfter: point, in: result), edits)
}

/// Find editable, non-overlapping occurrences in the current document.
/// Earlier registered rules own overlapping occurrences. Zero-width matches
/// remain supported by whole-document application, but have no clickable text.
public func findReplacementCandidates(_ rules: [ReplacementRule], in text: String)
  -> [ReplacementMatch]
{
  var candidates: [ReplacementMatch] = []
  for rule in rules {
    guard let application = ReplacementRuleApplication(rule: rule, to: text) else { continue }
    candidates = mergeCandidates(candidates, with: application.matches())
  }
  return candidates
}

private func mergeCandidates(
  _ accepted: [ReplacementMatch], with matches: [ReplacementMatch]
) -> [ReplacementMatch] {
  guard !matches.isEmpty else { return accepted }
  var merged: [ReplacementMatch] = []
  var remaining = accepted[...]
  for match in matches where match.range.length > 0 {
    while let first = remaining.first, NSMaxRange(first.range) <= match.range.location {
      merged.append(first)
      remaining = remaining.dropFirst()
    }
    if let first = remaining.first, first.range.location < NSMaxRange(match.range) {
      continue
    }
    merged.append(match)
  }
  merged.append(contentsOf: remaining)
  return merged
}

/// Apply one current-document match, using the same UTF-16 point mapping as
/// whole-document replacement. The caller must validate the match's snapshot.
public func applyReplacementMatch(
  _ match: ReplacementMatch, to text: String, insertionPoint: Int
) -> (text: String, insertionPoint: Int) {
  let application = applyReplacementMatchMapping(match, to: text, insertionPoint: insertionPoint)
  return (application.text, characterBoundary(atOrAfter: application.insertionPoint, in: application.text))
}

private func applyReplacementMatchMapping(
  _ match: ReplacementMatch, to text: String, insertionPoint: Int
) -> (text: String, insertionPoint: Int) {
  let result = (text as NSString).replacingCharacters(in: match.range, with: match.replacement)
  return (result, mapReplacementPoint(insertionPoint, through: match))
}

private func mapReplacementPoint(_ point: Int, through match: ReplacementMatch) -> Int {
  let start = match.range.location
  guard point > start else { return point }
  let replacementLength = match.replacement.utf16.count
  if point < NSMaxRange(match.range) {
    return start + min(point - start, replacementLength)
  }
  let (mappedPoint, overflow) = point.addingReportingOverflow(replacementLength - match.range.length)
  return overflow ? Int.max : mappedPoint
}

/// Select fully contained occurrences, or one occurrence at the caret.
/// At an adjacent boundary the leftmost occurrence owns the caret.
public func replacementTargets(
  _ candidates: [ReplacementMatch], selection: NSRange
) -> [ReplacementMatch] {
  if selection.length > 0 {
    return candidates.filter {
      $0.range.location >= selection.location && NSMaxRange($0.range) <= NSMaxRange(selection)
    }
  }
  return candidates.sorted { $0.range.location < $1.range.location }.first {
    selection.location >= $0.range.location && selection.location <= NSMaxRange($0.range)
  }.map { [$0] } ?? []
}

public enum ReplacementNavigationDirection: Sendable {
  case next
  case previous
}

/// Move through the ordered candidates returned by findReplacementCandidates.
/// An explicit target distinguishes the two candidates at a shared caret position.
public func replacementNavigationTarget(
  _ candidates: [ReplacementMatch], selection: NSRange,
  currentTarget: ReplacementMatch?, direction: ReplacementNavigationDirection
) -> ReplacementMatch? {
  if selection.length == 0,
    let current = currentTarget ?? replacementTargets(candidates, selection: selection).first,
    let index = candidates.firstIndex(of: current)
  {
    guard candidates.count > 1 else { return nil }
    switch direction {
    case .next: return index == candidates.count - 1 ? candidates.first : candidates[index + 1]
    case .previous: return index == 0 ? candidates.last : candidates[index - 1]
    }
  }

  switch direction {
  case .next:
    return candidates.first { $0.range.location > selection.location } ?? candidates.first
  case .previous:
    return candidates.last { $0.range.location < selection.location } ?? candidates.last
  }
}

/// Apply a validated, non-overlapping snapshot without searching generated text.
/// Descending edits preserve original ranges and map each UTF-16 point cumulatively.
public func applyReplacementMatches(
  _ matches: [ReplacementMatch], to text: String, insertionPoint: Int
) -> (text: String, insertionPoint: Int) {
  let application = matches.sorted { $0.range.location > $1.range.location }.reduce((text, insertionPoint)) {
    applyReplacementMatchMapping($1, to: $0.0, insertionPoint: $0.1)
  }
  return (application.0, characterBoundary(atOrAfter: application.1, in: application.0))
}

/// Preserve mapped coordinates until all edits finish: intermediate clusters
/// can change when a later replacement edits an adjacent character.
private func characterBoundary(atOrAfter point: Int, in text: String) -> Int {
  var boundary = 0
  for character in text {
    if boundary >= point { return boundary }
    boundary += character.utf16.count
  }
  return boundary
}

/// Find non-overlapping preview regions in the original UTF-16 coordinates.
/// A region's replacement is its final content after all registered rules,
/// including subsequent changes to only part of previously generated text.
public func findReplacementMatches(_ rules: [ReplacementRule], in text: String)
  -> [ReplacementMatch]
{
  var segments = [PreviewSegment(
    originalRange: NSRange(location: 0, length: text.utf16.count),
    units: Array(text.utf16), isReplacement: false)]
  var intermediateText = text
  for rule in rules {
    guard let application = ReplacementRuleApplication(rule: rule, to: intermediateText) else {
      continue
    }
    // All matches use the pre-rule coordinates, so edit from right to left.
    for match in application.matches().reversed() {
      replacePreviewSegment(match, in: &segments)
    }
    intermediateText = application.replacingMatches()
  }
  return segments.filter(\.isReplacement).map {
    ReplacementMatch(range: $0.originalRange, replacement: String(decoding: $0.units, as: UTF16.self))
  }
}

private struct PreviewSegment {
  let originalRange: NSRange
  var units: [UInt16]
  let isReplacement: Bool
}

/// Untouched text can be split exactly. Generated text keeps its original
/// region intact so partial later matches produce one final preview.
private func splitPreviewSegment(at position: Int, in segments: inout [PreviewSegment]) {
  var offset = 0
  for (index, segment) in segments.enumerated() {
    let local = position - offset
    if local > 0 && local < segment.units.count && !segment.isReplacement {
      segments.replaceSubrange(index...index, with: [
        PreviewSegment(
          originalRange: NSRange(location: segment.originalRange.location, length: local),
          units: Array(segment.units[..<local]), isReplacement: false),
        PreviewSegment(
          originalRange: NSRange(location: segment.originalRange.location + local,
            length: segment.originalRange.length - local),
          units: Array(segment.units[local...]), isReplacement: false),
      ])
      return
    }
    offset += segment.units.count
  }
}

private func replacePreviewSegment(_ match: ReplacementMatch, in segments: inout [PreviewSegment]) {
  let start = match.range.location
  let end = NSMaxRange(match.range)
  splitPreviewSegment(at: end, in: &segments)
  splitPreviewSegment(at: start, in: &segments)

  var offset = 0
  var first: Int?
  var last: Int?
  var regionStart = 0
  var insertionIndex = 0
  var originalPosition = 0
  for (index, segment) in segments.enumerated() {
    let segmentEnd = offset + segment.units.count
    if segmentEnd <= start {
      insertionIndex = index + 1
      originalPosition = NSMaxRange(segment.originalRange)
    }
    if (offset < end && segmentEnd > start)
      || (start == end && offset < start && segmentEnd > start)
    {
      if first == nil { first = index; regionStart = offset }
      last = index
    }
    offset = segmentEnd
  }

  guard let first, let last else {
    // A zero-width regex match at an existing boundary inserts new text.
    segments.insert(PreviewSegment(
      originalRange: NSRange(location: originalPosition, length: 0),
      units: Array(match.replacement.utf16), isReplacement: true), at: insertionIndex)
    return
  }
  var units = segments[first...last].flatMap(\.units)
  units.replaceSubrange((start - regionStart)..<(end - regionStart),
    with: match.replacement.utf16)
  let originalRange = NSRange(
    location: segments[first].originalRange.location,
    length: NSMaxRange(segments[last].originalRange) - segments[first].originalRange.location)
  segments.replaceSubrange(first...last, with: [PreviewSegment(
    originalRange: originalRange, units: units, isReplacement: true)])
}

/// Build an NSRegularExpression for the given rule. Returns nil for invalid or empty patterns.
private func buildRegex(for rule: ReplacementRule) -> NSRegularExpression? {
  let logger = Logger(subsystem: Logger.koechoSubsystem, category: "ReplacementRule")

  let regexPattern: String
  if rule.usesRegularExpression {
    guard !rule.pattern.isEmpty else { return nil }
    regexPattern = rule.pattern
  } else {
    // Regex alternation tries branches left to right, so a prefix could hide a longer match.
    let nonEmpty = rule.patternTexts.filter { !$0.isEmpty }
      .sorted { $0.utf16.count > $1.utf16.count }
    guard !nonEmpty.isEmpty else { return nil }
    let alternatives = nonEmpty.map { pattern in
      let escaped = NSRegularExpression.escapedPattern(for: pattern)
      return rule.matchesWholeWord ? "\\b\(escaped)\\b" : escaped
    }
    regexPattern = alternatives.joined(separator: "|")
  }

  do {
    return try NSRegularExpression(pattern: regexPattern)
  } catch {
    logger.warning("Invalid regex pattern '\(regexPattern)': \(error.localizedDescription)")
    return nil
  }
}

private func buildTemplate(for rule: ReplacementRule) -> String {
  rule.usesRegularExpression
    ? rule.replacement
    : NSRegularExpression.escapedTemplate(for: rule.replacement)
}
