import KoechoCore

struct PendingVoicePreview {
  private var displayedVoiceRange: UTF16Range
  private(set) var isDeleted = false

  init(range: UTF16Range) {
    displayedVoiceRange = range
  }

  mutating func applyUserEdit(_ edit: ReplacementMatch) {
    guard !isDeleted else { return }
    let hadDisplayedVoice = displayedVoiceRange.length > 0
    updateDisplayedVoiceRange(for: edit)
    isDeleted = hadDisplayedVoice && displayedVoiceRange.length == 0
  }

  mutating func applyAutomaticReplacements(_ edits: [ReplacementMatch]) {
    guard !isDeleted else { return }
    for edit in edits { updateDisplayedVoiceRange(for: edit) }
  }

  func affectsVoice(_ range: UTF16Range) -> Bool {
    range.upperBound > displayedVoiceRange.location && range.location < displayedVoiceRange.upperBound
  }

  private mutating func updateDisplayedVoiceRange(for edit: ReplacementMatch) {
    let delta = edit.replacement.utf16.count - edit.range.length
    if affectsVoice(edit.range) {
      let start = min(displayedVoiceRange.location, edit.range.location)
      let end = max(displayedVoiceRange.upperBound, edit.range.upperBound)
      displayedVoiceRange = UTF16Range(location: start, length: end - start + delta)
    } else if edit.range.upperBound <= displayedVoiceRange.location {
      displayedVoiceRange = UTF16Range(
        location: displayedVoiceRange.location + delta, length: displayedVoiceRange.length)
    }
  }
}
