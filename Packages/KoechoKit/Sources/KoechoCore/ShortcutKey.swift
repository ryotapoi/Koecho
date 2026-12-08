import Foundation

public enum Modifier: String, Codable, Comparable, Sendable {
  case control, option, shift, command

  /// macOS standard display order: ⌃ ⌥ ⇧ ⌘
  public var sortOrder: Int {
    switch self {
    case .control: 0
    case .option: 1
    case .shift: 2
    case .command: 3
    }
  }

  public static func < (lhs: Modifier, rhs: Modifier) -> Bool {
    lhs.sortOrder < rhs.sortOrder
  }

  public var symbol: String {
    switch self {
    case .control: "\u{2303}"  // ⌃
    case .option: "\u{2325}"  // ⌥
    case .shift: "\u{21E7}"  // ⇧
    case .command: "\u{2318}"  // ⌘
    }
  }
}

public struct ShortcutKey: Codable, Equatable, Hashable, Sendable {
  public let modifiers: Set<Modifier>
  public let character: String

  public init?(modifiers: Set<Modifier>, character: String) {
    let character = character.lowercased()
    guard let scalar = character.unicodeScalars.first,
      character.unicodeScalars.count == 1,
      (0x21...0x7E).contains(scalar.value),
      !modifiers.isDisjoint(with: [.control, .command, .option])
    else { return nil }

    self.modifiers = modifiers
    self.character = character
  }

  private enum CodingKeys: String, CodingKey {
    case modifiers, character
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let modifiers = try container.decode(Set<Modifier>.self, forKey: .modifiers)
    let character = try container.decode(String.self, forKey: .character)
    guard let shortcut = Self(modifiers: modifiers, character: character) else {
      throw DecodingError.dataCorrupted(
        .init(
          codingPath: decoder.codingPath,
          debugDescription:
            "A shortcut requires one printable ASCII character and Control, Command, or Option"
        ))
    }
    self = shortcut
  }

  public var displayName: String {
    let syms = modifiers.sorted().map(\.symbol).joined()
    return "\(syms)\(character.uppercased())"
  }

  static func decodeOptional(from data: Data?) throws -> ShortcutKey? {
    guard let data, !data.isEmpty else { return nil }
    return try JSONDecoder().decode(ShortcutKey.self, from: data)
  }

  static func encodeOptional(_ shortcut: ShortcutKey?) throws -> Data {
    // Empty Data records an explicitly disabled shortcut; a missing key may load a default.
    guard let shortcut else { return Data() }
    return try JSONEncoder().encode(shortcut)
  }
}
