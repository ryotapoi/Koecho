import Foundation

public struct UTF16Range: Equatable {
  public let location: Int
  public let length: Int

  public var upperBound: Int { location + length }

  public init(location: Int, length: Int) {
    self.location = location
    self.length = length
  }

  public init(utf16NSRange range: NSRange) {
    self.init(location: range.location, length: range.length)
  }

  public var nsRange: NSRange { NSRange(location: location, length: length) }

  public func contains(_ offset: Int) -> Bool {
    location <= offset && offset < upperBound
  }
}
