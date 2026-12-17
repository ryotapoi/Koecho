import Foundation
import SwiftParser
import SwiftSyntax

func writeSwiftCommentCounts(root: URL) throws {
  let paths = try JSONDecoder().decode(
    [String].self, from: FileHandle.standardInput.readDataToEndOfFile())
  let counts = try paths.map { path in
    let source = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    return swiftCommentLines(source, path: path)
  }
  try FileHandle.standardOutput.write(contentsOf: JSONEncoder().encode(counts))
}

private func swiftCommentLines(_ source: String, path: String) -> Int {
  let tree = Parser.parse(source: source)
  let locations = SourceLocationConverter(fileName: path, tree: tree)
  var lines: Set<Int> = []

  func count(_ trivia: Trivia, at start: AbsolutePosition) {
    var position = start
    for piece in trivia {
      let end = position + piece.sourceLength
      defer { position = end }
      let content: String
      switch piece {
      case .lineComment(let text), .blockComment(let text):
        content = String(text.dropFirst(2))
      case .docLineComment(let text), .docBlockComment(let text):
        content = String(text.dropFirst(3))
      default:
        continue
      }

      let first = locations.location(for: position).line
      let last = locations.location(for: end - SourceLength(utf8Length: 1)).line
      let payload = content.trimmingCharacters(in: .whitespaces)
      let directive =
        payload.hasPrefix("CHANGE-VERIFY:")
        || (first == 1 && URL(fileURLWithPath: path).lastPathComponent == "Package.swift"
          && payload.hasPrefix("swift-tools-version:"))
      let firstCounted = directive ? first + 1 : first
      if firstCounted <= last {
        lines.formUnion(firstCounted...last)
      }
    }
  }

  for token in tree.tokens(viewMode: .sourceAccurate) {
    count(token.leadingTrivia, at: token.position)
    count(token.trailingTrivia, at: token.endPositionBeforeTrailingTrivia)
  }
  return lines.count
}
