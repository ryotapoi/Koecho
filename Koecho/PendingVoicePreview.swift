import Foundation
import KoechoCore

struct PendingVoicePreview {
  private var displayedVoiceRange: NSRange
  private(set) var isDeleted = false

  init(range: NSRange) {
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

  func affectsVoice(_ range: NSRange) -> Bool {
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
}
