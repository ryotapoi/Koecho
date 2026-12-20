import SwiftSyntax

private let textViewPath = "Koecho/VoiceInputTextView.swift"
private let replacementMatchPath = "Packages/KoechoKit/Sources/KoechoCore/ReplacementRule.swift"

let textEditingBoundaryRule = SourceRule(
  id: "SR11",
  target: .swiftFiles(in: productionDirectories, requiring: [textViewPath, replacementMatchPath]),
  guards: [
    SourceGuard(id: "text-storage-write", message: "Reference textStorage only in Koecho/VoiceInputTextView.swift.") {
      tree, path in
      guard path != textViewPath else { return [] }
      let visitor = TextStorageReferences(viewMode: .sourceAccurate)
      visitor.walk(tree)
      return visitor.references
    },
    SourceGuard(id: "replacement-range", message: "Access replacementUTF16Range only in ReplacementMatch's init and nsRange conversion.") {
      tree, path in
      let visitor = ReplacementRangeAccess(path: path)
      visitor.walk(tree)
      return visitor.violations
    },
  ]
)

private final class TextStorageReferences: SyntaxVisitor {
  private(set) var references: [Syntax] = []

  override func visit(_ node: DeclReferenceExprSyntax) -> SyntaxVisitorContinueKind {
    if node.baseName.identifier?.name == "textStorage" {
      references.append(Syntax(node.baseName))
    }
    return .visitChildren
  }
}

private final class ReplacementRangeAccess: SyntaxVisitor {
  private let path: String
  private(set) var violations: [Syntax] = []

  init(path: String) {
    self.path = path
    super.init(viewMode: .sourceAccurate)
  }

  override func visit(_ node: DeclReferenceExprSyntax) -> SyntaxVisitorContinueKind {
    if node.baseName.text == "replacementUTF16Range", !isConversion(node) {
      violations.append(Syntax(node))
    }
    return .visitChildren
  }

  private func isConversion(_ node: DeclReferenceExprSyntax) -> Bool {
    guard path == replacementMatchPath else { return false }
    var ancestor = node.parent
    while let current = ancestor {
      if let function = current.as(FunctionDeclSyntax.self) {
        return function.name.text == "nsRange"
          && function.genericParameterClause == nil
          && function.signature.parameterClause.parameters.isEmpty
          && function.signature.effectSpecifiers == nil
          && function.signature.returnClause?.type.trimmedDescription == "NSRange"
          && !function.modifiers.contains { $0.name.text == "static" }
          && isReplacementMatchMember(current)
      }
      if current.is(InitializerDeclSyntax.self) {
        return isReplacementMatchMember(current) && isInitializationTarget(node)
      }
      ancestor = current.parent
    }
    return false
  }

  private func isInitializationTarget(_ node: DeclReferenceExprSyntax) -> Bool {
    guard let member = node.parent?.as(MemberAccessExprSyntax.self),
      member.base?.as(DeclReferenceExprSyntax.self)?.baseName.text == "self",
      let elements = member.parent?.as(ExprListSyntax.self),
      elements.parent?.is(SequenceExprSyntax.self) == true
    else { return false }
    return elements.first?.id == member.id
      && elements.dropFirst().first?.is(AssignmentExprSyntax.self) == true
  }

  private func isReplacementMatchMember(_ node: Syntax) -> Bool {
    node.parent?.parent?.parent?.parent?.as(StructDeclSyntax.self)?.name.text == "ReplacementMatch"
  }
}
