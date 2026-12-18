import SwiftSyntax

let viewBindingRule = SourceRule(
  id: "SR6",
  target: .swiftFiles(in: ["Koecho"]),
  guards: [
    SourceGuard(
      id: "projected-subscript",
      message: "Look up the row by ID instead of subscripting a projected value."
    ) { tree, _ in
      viewSubscripts(in: tree) { usesProjectedValue($0.calledExpression) }
    },
    SourceGuard(
      id: "getter-subscript",
      message: "Look up the row by ID instead of subscripting inside a Binding getter."
    ) { tree, _ in
      viewSubscripts(in: tree, matching: isInsideBindingGetter)
    },
  ]
)

private func viewSubscripts(
  in tree: Syntax, matching matches: (SubscriptCallExprSyntax) -> Bool
) -> [Syntax] {
  let visitor = ViewSubscripts()
  visitor.walk(tree)
  return visitor.subscripts.filter(matches).map(Syntax.init)
}

private final class ViewSubscripts: SyntaxVisitor {
  var subscripts: [SubscriptCallExprSyntax] = []

  init() {
    super.init(viewMode: .sourceAccurate)
  }

  override func visit(_ node: SubscriptCallExprSyntax) -> SyntaxVisitorContinueKind {
    var ancestor = node.parent
    while let scope = ancestor {
      if let declaration = scope.asProtocol(DeclGroupSyntax.self),
        declaration.inheritanceClause?.inheritedTypes.contains(where: {
          let type = $0.type
          return type.as(IdentifierTypeSyntax.self)?.name.text == "View"
            || (type.as(MemberTypeSyntax.self)?.name.text == "View"
              && type.as(MemberTypeSyntax.self)?.baseType
                .as(IdentifierTypeSyntax.self)?.name.text == "SwiftUI")
        }) == true
      {
        subscripts.append(node)
        break
      }
      ancestor = scope.parent
    }
    return .visitChildren
  }
}

private func usesProjectedValue(_ expression: ExprSyntax) -> Bool {
  if let reference = expression.as(DeclReferenceExprSyntax.self) {
    return isProjectedName(reference.baseName)
  }
  if let member = expression.as(MemberAccessExprSyntax.self) {
    return isProjectedName(member.declName.baseName)
      || member.base.map(usesProjectedValue) == true
  }
  return false
}

private func isProjectedName(_ token: TokenSyntax) -> Bool {
  let name = token.text
  return name.hasPrefix("$") && name.dropFirst().first?.isNumber == false
}

private func isInsideBindingGetter(_ node: SubscriptCallExprSyntax) -> Bool {
  var ancestor = node.parent
  while let scope = ancestor {
    if let argument = scope.as(LabeledExprSyntax.self),
      argument.label?.text == "get",
      argument.expression.is(ClosureExprSyntax.self),
      let call = scope.parent?.parent?.as(FunctionCallExprSyntax.self),
      isBindingInitializer(call.calledExpression)
    {
      return true
    }
    ancestor = scope.parent
  }
  return false
}

private func isBindingInitializer(_ expression: ExprSyntax) -> Bool {
  if let specialization = expression.as(GenericSpecializationExprSyntax.self) {
    return isBindingInitializer(specialization.expression)
  }
  if let member = expression.as(MemberAccessExprSyntax.self) {
    return member.base?.as(DeclReferenceExprSyntax.self)?.baseName.text == "SwiftUI"
      && member.declName.baseName.text == "Binding"
  }
  return expression.as(DeclReferenceExprSyntax.self)?.baseName.text == "Binding"
}
