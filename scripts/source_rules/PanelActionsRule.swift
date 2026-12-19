import SwiftSyntax

let panelActionsRule = SourceRule(
  id: "SR5",
  target: .swiftFiles(in: ["Koecho"]),
  guards: [
    SourceGuard(
      id: "disabled-from-state",
      message: "Pass a member of InputPanelState.AvailableActions directly to .disabled."
    ) { tree, path in
      let components = path.split(separator: "/")
      guard components.count == 2, components.first == "Koecho", let file = components.last,
        file.hasPrefix("InputPanel") || file == "MenuBarContent.swift"
          || file == "PromptInputView.swift" || file == "RecognitionLanguageMenu.swift"
      else { return [] }

      let visitor = PanelActionsViolations(isMenuBar: file == "MenuBarContent.swift")
      visitor.walk(tree)
      return visitor.violations
    }
  ]
)

private final class PanelActionsViolations: SyntaxVisitor {
  let isMenuBar: Bool
  var violations: [Syntax] = []

  init(isMenuBar: Bool) {
    self.isMenuBar = isMenuBar
    super.init(viewMode: .sourceAccurate)
  }

  override func visit(_ call: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
    guard let modifier = call.calledExpression.as(MemberAccessExprSyntax.self),
      modifier.declName.baseName.text == "disabled"
    else { return .visitChildren }

    if !(isMenuBar && isCopyLastContentButton(modifier.base)),
      !(call.arguments.count == 1 && isPanelAction(call.arguments.first?.expression))
    {
      violations.append(Syntax(modifier.declName))
    }
    return .visitChildren
  }

  private func isPanelAction(_ expression: ExprSyntax?) -> Bool {
    guard let member = expression?.as(MemberAccessExprSyntax.self), let base = member.base else {
      return false
    }

    if member.declName.baseName.text == "executionDisabled",
      let call = base.as(FunctionCallExprSyntax.self),
      let method = call.calledExpression.as(MemberAccessExprSyntax.self),
      method.declName.baseName.text == "scriptAction",
      call.arguments.count == 1, call.arguments.first?.label?.text == "for"
    {
      return isAvailableActionsReference(method.base)
    }
    return isAvailableActionsReference(base)
  }

  private func isAvailableActionsReference(_ expression: ExprSyntax?) -> Bool {
    guard let reference = expression?.as(DeclReferenceExprSyntax.self) else { return false }
    let name = reference.baseName.text
    var scope = reference.parent
    while let node = scope {
      if let block = node.as(CodeBlockItemListSyntax.self),
        let statementBinding = block.reversed().lazy
          .filter({ $0.endPosition <= reference.position })
          .compactMap({ self.availableActionsBinding(named: name, in: $0) }).first
      {
        return statementBinding
      }
      if let closure = node.as(ClosureExprSyntax.self),
        let closureBinding = availableActionsBinding(named: name, in: closure)
      {
        return closureBinding
      }
      if let function = node.as(FunctionDeclSyntax.self),
        let parameter = function.signature.parameterClause.parameters.first(where: {
          ($0.secondName ?? $0.firstName).text == name
        })
      {
        return isAvailableActionsType(parameter.type)
      }
      if let members = node.as(MemberBlockSyntax.self),
        let binding = matchingBinding(
          in: members.members.compactMap { $0.decl.as(VariableDeclSyntax.self) }, name: name
        )
      {
        return isAvailableActionsType(binding.typeAnnotation?.type)
      }
      if introducesPatternBinding(named: name, in: node, at: reference.position) {
        return false
      }
      scope = node.parent
    }
    return false
  }

  private func availableActionsBinding(named name: String, in closure: ClosureExprSyntax)
    -> Bool?
  {
    if let parameter = availableActionsParameter(named: name, in: closure.signature) {
      return parameter
    }
    if closure.signature?.capture?.items.contains(where: {
      $0.name.text == name && $0.initializer != nil
    }) == true {
      return false
    }
    return nil
  }

  private func availableActionsParameter(named name: String, in signature: ClosureSignatureSyntax?)
    -> Bool?
  {
    switch signature?.parameterClause {
    case .parameterClause(let clause):
      return clause.parameters.first { ($0.secondName ?? $0.firstName).text == name }
        .map { isAvailableActionsType($0.type) }
    case .simpleInput(let parameters):
      return parameters.contains { $0.name.text == name } ? false : nil
    case nil:
      return nil
    @unknown default:
      return false
    }
  }

  private func availableActionsBinding(named name: String, in statement: CodeBlockItemSyntax)
    -> Bool?
  {
    if let declaration = statement.item.as(VariableDeclSyntax.self),
      let binding = matchingBinding(in: [declaration], name: name)
    {
      return binding.pattern.is(IdentifierPatternSyntax.self)
        && isAvailableActionsType(binding.typeAnnotation?.type)
    }
    if let guardStatement = statement.item.as(GuardStmtSyntax.self),
      binds(name, in: guardStatement.conditions, before: statement.endPosition)
    {
      return false
    }
    if let conditional = statement.item.as(IfConfigDeclSyntax.self),
      conditional.clauses.compactMap({ $0.elements?.as(CodeBlockItemListSyntax.self) })
        .joined().contains(where: { availableActionsBinding(named: name, in: $0) != nil })
    {
      return false
    }
    return nil
  }

  private func introducesPatternBinding(
    named name: String, in scope: Syntax, at position: AbsolutePosition
  ) -> Bool {
    if let conditional = scope.as(IfExprSyntax.self), position < conditional.body.endPosition {
      return binds(name, in: conditional.conditions, before: position)
    }
    if let loop = scope.as(WhileStmtSyntax.self) {
      return binds(name, in: loop.conditions, before: position)
    }
    if let guardStatement = scope.as(GuardStmtSyntax.self),
      position < guardStatement.body.position
    {
      return binds(name, in: guardStatement.conditions, before: position)
    }
    if let loop = scope.as(ForStmtSyntax.self), loop.sequence.endPosition <= position {
      return declares(name, in: Syntax(loop.pattern))
    }
    if let switchCase = scope.as(SwitchCaseSyntax.self),
      let label = switchCase.label.as(SwitchCaseLabelSyntax.self)
    {
      return label.caseItems.contains { declares(name, in: Syntax($0.pattern)) }
    }
    if let catchClause = scope.as(CatchClauseSyntax.self) {
      return catchClause.catchItems.contains {
        $0.pattern.map { declares(name, in: Syntax($0)) } ?? false
      }
    }
    return false
  }

  private func binds(
    _ name: String, in conditions: ConditionElementListSyntax, before position: AbsolutePosition
  ) -> Bool {
    conditions.filter { $0.endPosition <= position }.contains { condition in
      let pattern =
        condition.condition.as(OptionalBindingConditionSyntax.self)?.pattern
        ?? condition.condition.as(MatchingPatternConditionSyntax.self)?.pattern
      return pattern.map { declares(name, in: Syntax($0)) } ?? false
    }
  }

  private func matchingBinding(in declarations: [VariableDeclSyntax], name: String)
    -> PatternBindingSyntax?
  {
    declarations.lazy.flatMap(\.bindings).first { declares(name, in: Syntax($0.pattern)) }
  }

  private func declares(_ name: String, in pattern: Syntax) -> Bool {
    if let identifier = pattern.as(IdentifierPatternSyntax.self) {
      return identifier.identifier.text == name
    }
    return pattern.children(viewMode: .sourceAccurate).contains { declares(name, in: $0) }
  }

  private func isAvailableActionsType(_ type: TypeSyntax?) -> Bool {
    guard let type = type?.as(MemberTypeSyntax.self) else { return false }
    return type.name.text == "AvailableActions"
      && type.baseType.as(IdentifierTypeSyntax.self)?.name.text == "InputPanelState"
  }

  private func isCopyLastContentButton(_ base: ExprSyntax?) -> Bool {
    guard let call = base?.as(FunctionCallExprSyntax.self) else { return false }
    if let modifier = call.calledExpression.as(MemberAccessExprSyntax.self) {
      return isCopyLastContentButton(modifier.base)
    }
    return call.calledExpression.as(DeclReferenceExprSyntax.self)?.baseName.text == "Button"
      && call.arguments.first?.expression.as(StringLiteralExprSyntax.self)?.representedLiteralValue
        == "Copy Last Content"
  }
}
