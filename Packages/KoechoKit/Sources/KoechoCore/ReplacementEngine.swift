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
        range: UTF16Range(utf16NSRange: match.range),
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
  let result = applyReplacementRules(rules, to: text, insertionPoints: [insertionPoint])
  return (result.text, result.insertionPoints[0], result.edits)
}

public func applyReplacementRules(
  _ rules: [ReplacementRule], to text: String, insertionPoints: [Int]
) -> (text: String, insertionPoints: [Int], edits: [ReplacementMatch]) {
  var result = text
  var points = insertionPoints
  var edits: [ReplacementMatch] = []
  for rule in rules {
    guard let application = ReplacementRuleApplication(rule: rule, to: result) else { continue }
    let matches = application.matches()
    let replacedText = application.replacingMatches()
    if !replacedText.utf16.elementsEqual(result.utf16) {
      let source = result as NSString
      let changedMatches = matches.filter {
        !source.substring(with: $0.nsRange()).utf16.elementsEqual($0.replacement.utf16)
      }
      edits.append(contentsOf: changedMatches.reversed())
    }
    for match in matches.reversed() {
      for index in points.indices {
        points[index] = mapReplacementPoint(points[index], through: match)
      }
    }
    result = replacedText
  }
  return (result, points.map { characterBoundary(atOrAfter: $0, in: result) }, edits)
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
    while let first = remaining.first, first.range.upperBound <= match.range.location {
      merged.append(first)
      remaining = remaining.dropFirst()
    }
    if let first = remaining.first, first.range.location < match.range.upperBound {
      continue
    }
    merged.append(match)
  }
  merged.append(contentsOf: remaining)
  return merged
}

private func mapReplacementPoint(_ point: Int, through match: ReplacementMatch) -> Int {
  let start = match.range.location
  guard point > start else { return point }
  let replacementLength = match.replacement.utf16.count
  if point < match.range.upperBound {
    return start + min(point - start, replacementLength)
  }
  let (mappedPoint, overflow) = point.addingReportingOverflow(replacementLength - match.range.length)
  return overflow ? Int.max : mappedPoint
}

/// Returns fully contained occurrences or a single occurrence at the caret.
/// At an adjacent boundary the leftmost occurrence owns the caret.
public func replacementTargets(
  _ candidates: [ReplacementMatch], selection: UTF16Range
) -> [ReplacementMatch] {
  if selection.length > 0 {
    return candidates.filter {
      $0.range.location >= selection.location && $0.range.upperBound <= selection.upperBound
    }
  }
  return candidates.sorted { $0.range.location < $1.range.location }.first {
    selection.location >= $0.range.location && selection.location <= $0.range.upperBound
  }.map { [$0] } ?? []
}

public enum ReplacementNavigationDirection: Sendable {
  case next
  case previous
}

/// An explicit target distinguishes the two candidates at a shared caret position.
public func replacementNavigationTarget(
  _ candidates: [ReplacementMatch], selection: UTF16Range,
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

public struct ReplacementApplication {
  public let text: String
  private let edits: [ReplacementMatch]

  /// Pass a validated snapshot of non-overlapping matches in the original `text`.
  /// Replacements use these ranges without searching the generated text.
  public init(_ matches: [ReplacementMatch], to text: String) {
    let edits = matches.sorted { $0.range.location > $1.range.location }
    self.edits = edits
    self.text = edits.reduce(text) { result, edit in
      (result as NSString).replacingCharacters(in: edit.nsRange(), with: edit.replacement)
    }
  }

  public func mapInsertionPoint(_ point: Int) -> Int {
    let mappedPoint = edits.reduce(point) { mapReplacementPoint($0, through: $1) }
    return characterBoundary(atOrAfter: mappedPoint, in: text)
  }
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
    originalRange: UTF16Range(location: 0, length: text.utf16.count),
    units: Array(text.utf16), isReplacement: false)]
  var intermediateText = text
  for rule in rules {
    guard let application = ReplacementRuleApplication(rule: rule, to: intermediateText) else {
      continue
    }
    var boundary = PreviewBoundary(index: segments.endIndex, offset: intermediateText.utf16.count)
    for match in application.matches().reversed() {
      replacePreviewSegment(match, in: &segments, before: &boundary)
    }
    intermediateText = application.replacingMatches()
  }
  return segments.filter(\.isReplacement).map {
    ReplacementMatch(range: $0.originalRange, replacement: String(decoding: $0.units, as: UTF16.self))
  }
}

private struct PreviewSegment {
  let originalRange: UTF16Range
  let units: [UInt16]
  let isReplacement: Bool
}

private struct PreviewBoundary {
  var index: Int
  var offset: Int

  mutating func moveLeft(past segment: PreviewSegment) {
    index -= 1
    offset -= segment.units.count
  }
}

private func splitPreviewSegment(at local: Int, index: Int, in segments: inout [PreviewSegment]) {
  let segment = segments[index]
  segments.replaceSubrange(index...index, with: [
    PreviewSegment(
      originalRange: UTF16Range(location: segment.originalRange.location, length: local),
      units: Array(segment.units[..<local]), isReplacement: false),
    PreviewSegment(
      originalRange: UTF16Range(location: segment.originalRange.location + local,
        length: segment.originalRange.length - local),
      units: Array(segment.units[local...]), isReplacement: false),
  ])
}

private func replacePreviewSegment(
  _ match: ReplacementMatch, in segments: inout [PreviewSegment], before right: inout PreviewBoundary
) {
  let start = match.range.location
  let end = match.range.upperBound

  while right.index > 0 {
    let segment = segments[right.index - 1]
    let segmentStart = right.offset - segment.units.count
    if start == end && right.offset == end { break }
    if segmentStart < end {
      if end < right.offset && !segment.isReplacement {
        splitPreviewSegment(at: end - segmentStart, index: right.index - 1, in: &segments)
        right.offset = end
      }
      break
    }
    right.moveLeft(past: segment)
  }

  // Splitting a generated segment would lose the original range of the whole preview.
  var left = right
  while left.offset > start {
    let segment = segments[left.index - 1]
    let segmentStart = left.offset - segment.units.count
    if segmentStart < start && !segment.isReplacement {
      splitPreviewSegment(at: start - segmentStart, index: left.index - 1, in: &segments)
      left.offset = start
      right.index += 1
      break
    }
    left.moveLeft(past: segment)
  }

  let originalRange: UTF16Range
  if left.index < right.index {
    let first = segments[left.index]
    let last = segments[right.index - 1]
    originalRange = UTF16Range(
      location: first.originalRange.location,
      length: last.originalRange.upperBound - first.originalRange.location)
  } else {
    let originalPosition = left.index == 0 ? 0 : segments[left.index - 1].originalRange.upperBound
    originalRange = UTF16Range(location: originalPosition, length: 0)
  }
  var units = segments[left.index..<right.index].flatMap(\.units)
  units.replaceSubrange((start - left.offset)..<(end - left.offset), with: match.replacement.utf16)
  segments.replaceSubrange(left.index..<right.index, with: [
    PreviewSegment(originalRange: originalRange, units: units, isReplacement: true)
  ])
  right = PreviewBoundary(index: left.index + 1, offset: left.offset + units.count)
}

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
