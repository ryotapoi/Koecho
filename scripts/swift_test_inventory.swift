import Foundation
import SwiftParser
import SwiftSyntax

private final class TestFunctions: SyntaxVisitor {
  private(set) var names: [String] = []

  override func visit(_ node: FunctionDeclSyntax) -> SyntaxVisitorContinueKind {
    let isSwiftTest = node.attributes.contains { element in
      guard let attribute = element.as(AttributeSyntax.self) else { return false }
      let name = attribute.attributeName.trimmedDescription
      return name == "Test" || name == "Testing.Test"
    }
    if isSwiftTest || node.name.text.hasPrefix("test") {
      names.append(node.name.text)
    }
    return .skipChildren
  }
}

do {
  let input = FileHandle.standardInput.readDataToEndOfFile()
  let sources = try JSONDecoder().decode([String: [String]].self, from: input)
  let tests = sources.mapValues { versions in
    versions.map { source in
      let visitor = TestFunctions(viewMode: .sourceAccurate)
      visitor.walk(Parser.parse(source: source))
      return visitor.names
    }
  }
  try FileHandle.standardOutput.write(contentsOf: JSONEncoder().encode(tests))
} catch {
  FileHandle.standardError.write(Data("swift-test-inventory: \(error)\n".utf8))
  exit(1)
}
