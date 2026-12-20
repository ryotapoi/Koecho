import Foundation
import SwiftSyntax

private let suppressionDirectories = productionDirectories + testDirectories + ["KoechoUITests"]

let concurrencySuppressionRule = SourceRule(
  id: "SR10",
  target: .swiftFiles(in: suppressionDirectories),
  guards: [
    SourceGuard(id: "suppression", message: "Count this concurrency suppression in human-review.sh.") {
      tree, _ in SuppressionVisitor.find(in: tree).map(\.node)
    },
  ],
  reportingOnly: true
)

private struct SuppressionInventory: Encodable {
  let counts: [String: Int]
  let lines: [String: Set<Int>]
}

func writeConcurrencySuppressionInventory(root: URL) throws {
  let paths = try concurrencySuppressionRule.target.paths(in: root)
  var counts = Dictionary(uniqueKeysWithValues: SuppressionKind.allCases.map { ($0.rawValue, 0) })
  var lines: [String: Set<Int>] = [:]
  for path in paths {
    let input = try SourceRuleInput(path, in: root)
    for occurrence in SuppressionVisitor.find(in: Syntax(input.tree)) {
      counts[occurrence.kind.rawValue, default: 0] += 1
      let first = input.locations.location(for: occurrence.node.positionAfterSkippingLeadingTrivia).line
      let last = input.locations.location(for: occurrence.end - SourceLength(utf8Length: 1)).line
      lines[path, default: []].formUnion(first...last)
    }
  }
  try FileHandle.standardOutput.write(contentsOf: JSONEncoder().encode(SuppressionInventory(counts: counts, lines: lines)))
}

private enum SuppressionKind: String, CaseIterable {
  case uncheckedSendable = "@unchecked Sendable"
  case unsafeNonisolated = "nonisolated(unsafe)"
  case preconcurrency = "@preconcurrency"
}

private final class SuppressionVisitor: SyntaxVisitor {
  struct Occurrence {
    let kind: SuppressionKind
    let node: Syntax
    let end: AbsolutePosition
  }

  private var occurrences: [Occurrence] = []

  static func find(in tree: Syntax) -> [Occurrence] {
    let visitor = Self(viewMode: .sourceAccurate)
    visitor.walk(tree)
    return visitor.occurrences
  }

  override func visit(_ node: AttributedTypeSyntax) -> SyntaxVisitorContinueKind {
    if isSendable(node.baseType),
      let attribute = node.attributes.compactMap({ $0.as(AttributeSyntax.self) })
        .first(where: { $0.attributeName.trimmedDescription == "unchecked" })
    {
      occurrences.append(Occurrence(kind: .uncheckedSendable, node: Syntax(attribute),
                                    end: node.baseType.endPositionBeforeTrailingTrivia))
    }
    return .visitChildren
  }

  private func isSendable(_ type: TypeSyntax) -> Bool {
    if let name = type.as(IdentifierTypeSyntax.self) {
      return name.name.text == "Sendable"
    }
    guard let qualified = type.as(MemberTypeSyntax.self) else { return false }
    return qualified.name.text == "Sendable"
      && qualified.baseType.as(IdentifierTypeSyntax.self)?.name.text == "Swift"
  }

  override func visit(_ node: DeclModifierSyntax) -> SyntaxVisitorContinueKind {
    if node.name.text == "nonisolated", node.detail?.detail.text == "unsafe" {
      occurrences.append(Occurrence(kind: .unsafeNonisolated, node: Syntax(node),
                                    end: node.endPositionBeforeTrailingTrivia))
    }
    return .visitChildren
  }

  override func visit(_ node: AttributeSyntax) -> SyntaxVisitorContinueKind {
    if node.attributeName.trimmedDescription == "preconcurrency" {
      occurrences.append(Occurrence(kind: .preconcurrency, node: Syntax(node),
                                    end: node.endPositionBeforeTrailingTrivia))
    }
    return .visitChildren
  }
}
