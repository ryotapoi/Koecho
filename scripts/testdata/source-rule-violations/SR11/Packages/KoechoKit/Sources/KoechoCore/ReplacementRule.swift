public struct ReplacementMatch {
  private let replacementUTF16Range: NSRange

  public init(range: NSRange) {
    self.replacementUTF16Range = range
  }

  public func nsRange() -> NSRange {
    replacementUTF16Range
  }

  func directAccess() -> Int {
    replacementUTF16Range.location
  }

  func viaKeyPath() -> KeyPath<Self, NSRange> {
    \.replacementUTF16Range
  }

  public func nsRange(in context: String) -> NSRange {
    replacementUTF16Range
  }

  public init(existing: ReplacementMatch) {
    self.replacementUTF16Range = existing.replacementUTF16Range
  }
}
