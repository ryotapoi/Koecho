import SwiftSyntax

let asyncOwnershipRule = SourceRule(
  id: "SR9",
  target: .swiftFiles(in: ["Koecho", "Packages/KoechoKit/Sources"]),
  guards: [
    SourceGuard(
      id: "owned-assignment",
      message:
        "Apply state assignments after await in the ownership check’s applyIfCurrent closure.",
      prepare: { files in
        let declarations = StateOwnerDeclarations(files: files)
        return { tree, path in
          let visitor = AsyncOwnershipViolations(declarations: declarations.inModule(of: path))
          visitor.walk(tree)
          return visitor.violations
        }
      }
    )
  ],
  ratchet: "scripts/testdata/async-ownership.golden"
)

private struct StateOwnerDeclarations {
  private let modules: [String: [String: [DeclSyntax]]]

  init(files: [SourceRuleFile]) {
    var modules: [String: [String: [DeclSyntax]]] = [:]
    for file in files {
      let module = Self.module(of: file.relativePath)
      for statement in file.tree.statements {
        guard let declaration = statement.item.as(DeclSyntax.self),
          let group = declaration.asProtocol(DeclGroupSyntax.self),
          let name = declaration.asProtocol(NamedDeclSyntax.self)?.name.text,
          !group.modifiers.contains(where: { ["private", "fileprivate"].contains($0.name.text) })
        else { continue }
        modules[module, default: [:]][name, default: []].append(declaration)
      }
    }
    self.modules = modules
  }

  func inModule(of path: String) -> [String: [DeclSyntax]] {
    modules[Self.module(of: path)] ?? [:]
  }

  private static func module(of path: String) -> String {
    let components = path.split(separator: "/")
    if components.starts(with: ["Packages", "KoechoKit", "Sources"]), components.count > 3 {
      return String(components[3])
    }
    return "Koecho"
  }
}

private final class AsyncOwnershipViolations: SyntaxVisitor {
  private struct Execution {
    var tracksAwait: Bool
    var suspended = false
    var suspensionCount = 0
  }

  private struct DeferredBody {
    let body: CodeBlockSyntax
    let bindings: [[String: Binding]]
    let registration: Execution
  }

  private struct IfBranches {
    var conditionSuspended = false
    var continuingBodySuspended = false
  }

  private struct SwitchBranches {
    let switchID: SyntaxIdentifier
    var matchingSuspended: Bool
    var fallthroughSuspended = false
    var continuingCaseSuspended = false
  }

  private enum Binding {
    case local
    case owner
    case token
    case publisher

    init(type: TypeSyntax?) {
      self.init(
        typeName: type?.as(IdentifierTypeSyntax.self)?.name.text
          ?? type?.as(MemberTypeSyntax.self)?.name.text)
    }

    init(typeName: String?) {
      switch typeName {
      case "AsyncOperationOwner": self = .owner
      case "AsyncOperationToken": self = .token
      case "AnyPublisher", "PassthroughSubject", "CurrentValueSubject", "Published", "Publisher":
        self = .publisher
      default: self = .local
      }
    }
  }

  private struct Owner {
    let members: [String: Binding]
  }

  private let declarations: [String: [DeclSyntax]]
  private var executions: [Execution] = []
  private var conditionalBranches: [IfBranches] = []
  private var switchBranches: [SwitchBranches] = []
  private var owners: [Owner?] = []
  private var bindings: [[String: Binding]] = []
  private var deferredBodies: [[DeferredBody]] = []
  private(set) var violations: [Syntax] = []

  init(declarations: [String: [DeclSyntax]]) {
    self.declarations = declarations
    super.init(viewMode: .sourceAccurate)
  }

  private func stateOwner(in block: MemberBlockSyntax) -> Owner {
    let properties = block.members.compactMap { $0.decl.as(VariableDeclSyntax.self) }
      .filter { !$0.modifiers.contains { ["static", "class"].contains($0.name.text) } }
      .flatMap(\.bindings)
    var members: [String: Binding] = [:]
    for property in properties {
      let binding = binding(for: property)
      for name in patternNames(property.pattern) { members[name] = binding }
    }
    return Owner(members: members)
  }

  private func isView(_ declaration: StructDeclSyntax) -> Bool {
    declaration.inheritanceClause?.inheritedTypes.contains {
      ["View", "SwiftUI.View"].contains($0.type.trimmedDescription)
    } == true
  }

  private func enterType(_ owner: Owner?) -> SyntaxVisitorContinueKind {
    owners.append(owner)
    executions.append(Execution(tracksAwait: false))
    return .visitChildren
  }

  private func leaveType() {
    executions.removeLast()
    owners.removeLast()
  }

  override func visit(_ node: ClassDeclSyntax) -> SyntaxVisitorContinueKind {
    enterType(stateOwner(in: node.memberBlock))
  }

  override func visitPost(_ node: ClassDeclSyntax) { leaveType() }

  override func visit(_ node: ActorDeclSyntax) -> SyntaxVisitorContinueKind {
    enterType(stateOwner(in: node.memberBlock))
  }

  override func visitPost(_ node: ActorDeclSyntax) { leaveType() }

  override func visit(_ node: StructDeclSyntax) -> SyntaxVisitorContinueKind {
    enterType(isView(node) ? nil : stateOwner(in: node.memberBlock))
  }

  override func visitPost(_ node: StructDeclSyntax) { leaveType() }

  override func visit(_ node: EnumDeclSyntax) -> SyntaxVisitorContinueKind {
    enterType(nil)
  }

  override func visitPost(_ node: EnumDeclSyntax) { leaveType() }

  override func visit(_ node: ExtensionDeclSyntax) -> SyntaxVisitorContinueKind {
    guard let typeName = node.extendedType.as(IdentifierTypeSyntax.self)?.name.text else {
      return enterType(nil)
    }
    let file = node.root.as(SourceFileSyntax.self)
    let local = file?.statements.lazy.compactMap { $0.item.as(DeclSyntax.self) }.first {
      $0.asProtocol(NamedDeclSyntax.self)?.name.text == typeName
    }
    let moduleMatches = declarations[typeName] ?? []
    let matching = local ?? (moduleMatches.count == 1 ? moduleMatches.first : nil)
    switch matching?.asProtocol(DeclGroupSyntax.self) {
    case let declaration as ClassDeclSyntax:
      return enterType(stateOwner(in: declaration.memberBlock))
    case let declaration as ActorDeclSyntax:
      return enterType(stateOwner(in: declaration.memberBlock))
    case let declaration as StructDeclSyntax where !isView(declaration):
      return enterType(stateOwner(in: declaration.memberBlock))
    default:
      return enterType(nil)
    }
  }

  override func visitPost(_ node: ExtensionDeclSyntax) { leaveType() }

  override func visit(_ node: FunctionDeclSyntax) -> SyntaxVisitorContinueKind {
    let isInstance = !node.modifiers.contains { ["static", "class"].contains($0.name.text) }
    executions.append(
      Execution(
        tracksAwait: isInstance && node.signature.effectSpecifiers?.asyncSpecifier != nil))
    bindings.append(parameters(in: node.signature.parameterClause.parameters))
    return .visitChildren
  }

  override func visitPost(_ node: FunctionDeclSyntax) {
    bindings.removeLast()
    executions.removeLast()
  }

  override func visit(_ node: ClosureExprSyntax) -> SyntaxVisitorContinueKind {
    let call = enclosingCall(of: node)
    let callee = call.map { unspecialized($0.calledExpression) }
    let member = callee?.as(MemberAccessExprSyntax.self)
    let name =
      member?.declName.baseName.text
      ?? callee?.as(DeclReferenceExprSyntax.self)?.baseName.text
    let taskType = member?.base.map { unspecialized($0).trimmedDescription }
    let startsTask = name == "Task" || (name == "detached" && taskType == "Task")
    let receiver = member?.base.flatMap { referenceBinding($0) }
    let appliesOwnership = name == "applyIfCurrent" && (receiver == .owner || receiver == .token)
    let subscribesToPublisher = name == "sink" && member?.base.map(isPublisher) == true
    if startsTask {
      executions.append(Execution(tracksAwait: true))
    } else if appliesOwnership || subscribesToPublisher {
      executions.append(Execution(tracksAwait: false))
    } else {
      executions.append(
        Execution(
          tracksAwait: executions.last?.tracksAwait == true,
          suspended: executions.last?.suspended == true))
    }

    var locals: [String: Binding] = [:]
    for capture in node.signature?.capture?.items ?? [] {
      locals[capture.name.text] = .local
    }
    if let parameters = node.signature?.parameterClause {
      switch parameters {
      case .simpleInput(let list):
        for parameter in list { locals[parameter.name.text] = .local }
      case .parameterClause(let clause):
        for parameter in clause.parameters {
          locals[(parameter.secondName ?? parameter.firstName).text] = Binding(type: parameter.type)
        }
      @unknown default:
        break
      }
    }
    bindings.append(locals)
    return .visitChildren
  }

  override func visitPost(_ node: ClosureExprSyntax) {
    bindings.removeLast()
    executions.removeLast()
  }

  override func visit(_ node: CodeBlockSyntax) -> SyntaxVisitorContinueKind {
    if let branch = node.parent?.as(IfExprSyntax.self) {
      if branch.body.id == node.id {
        conditionalBranches[conditionalBranches.count - 1].conditionSuspended =
          executions.last?.suspended == true
      } else {
        bindings[bindings.count - 1].removeAll()
      }
    }
    return .visitChildren
  }

  override func visitPost(_ node: CodeBlockSyntax) {
    guard let branch = node.parent?.as(IfExprSyntax.self), branch.body.id == node.id else { return }
    let index = conditionalBranches.count - 1
    conditionalBranches[index].continuingBodySuspended =
      !exits(node.statements) && executions.last?.suspended == true
    setSuspended(conditionalBranches[index].conditionSuspended)
  }

  override func visit(_ node: CodeBlockItemListSyntax) -> SyntaxVisitorContinueKind {
    bindings.append([:])
    deferredBodies.append([])
    return .visitChildren
  }

  override func visitPost(_ node: CodeBlockItemListSyntax) {
    let bodies = deferredBodies.removeLast()
    bindings.removeLast()
    guard !bodies.isEmpty, let end = executions.last else { return }
    let enclosingBindings = bindings
    for deferred in bodies.reversed() {
      bindings = deferred.bindings
      setSuspended(
        deferred.registration.suspended
          || deferred.registration.suspensionCount < end.suspensionCount)
      walk(deferred.body)
    }
    bindings = enclosingBindings
    setSuspended(end.suspended)
  }

  override func visit(_ node: DeferStmtSyntax) -> SyntaxVisitorContinueKind {
    guard let execution = executions.last, !deferredBodies.isEmpty else { return .visitChildren }
    deferredBodies[deferredBodies.count - 1].append(
      DeferredBody(body: node.body, bindings: bindings, registration: execution))
    return .skipChildren
  }

  override func visit(_ node: GuardStmtSyntax) -> SyntaxVisitorContinueKind {
    bindings.append([:])
    walk(node.conditions)
    let conditionBindings = bindings.removeLast()
    let conditionSuspended = executions.last?.suspended == true
    walk(node.body)
    setSuspended(conditionSuspended)
    bindings[bindings.count - 1].merge(conditionBindings) { _, new in new }
    return .skipChildren
  }

  override func visitPost(_ node: VariableDeclSyntax) {
    guard node.parent?.is(CodeBlockItemSyntax.self) == true, !bindings.isEmpty else { return }
    for property in node.bindings {
      let value = binding(for: property)
      for name in patternNames(property.pattern) { bindings[bindings.count - 1][name] = value }
    }
  }

  override func visit(_ node: IfExprSyntax) -> SyntaxVisitorContinueKind {
    if node.parent?.is(IfExprSyntax.self) == true { bindings[bindings.count - 1].removeAll() }
    conditionalBranches.append(IfBranches())
    bindings.append([:])
    return .visitChildren
  }

  override func visitPost(_ node: IfExprSyntax) {
    bindings.removeLast()
    let then = conditionalBranches.removeLast()
    let continuation: Bool
    switch node.elseBody {
    case .codeBlock(let block): continuation = !exits(block.statements)
    case .ifExpr(let nested): continuation = !exits(nested)
    default: continuation = true
    }
    setSuspended(
      then.conditionSuspended || then.continuingBodySuspended
        || (continuation && executions.last?.suspended == true))
  }

  override func visit(_ node: SwitchExprSyntax) -> SyntaxVisitorContinueKind {
    walk(node.subject)
    switchBranches.append(
      SwitchBranches(switchID: node.id, matchingSuspended: executions.last?.suspended == true))
    walk(node.cases)
    let branches = switchBranches.removeLast()
    setSuspended(branches.continuingCaseSuspended)
    return .skipChildren
  }

  override func visit(_ node: SwitchCaseSyntax) -> SyntaxVisitorContinueKind {
    let index = switchBranches.count - 1
    let enteredByFallthrough = switchBranches[index].fallthroughSuspended
    switchBranches[index].fallthroughSuspended = false
    setSuspended(switchBranches[index].matchingSuspended)
    walk(node.label)
    let matchingSuspended = executions.last?.suspended == true
    switchBranches[index].matchingSuspended = matchingSuspended
    setSuspended(matchingSuspended || enteredByFallthrough)
    let pattern = node.label.as(SwitchCaseLabelSyntax.self)?.caseItems.first?.pattern
    bindings.append(pattern.map(matchingBindings) ?? [:])
    walk(node.statements)
    bindings.removeLast()
    if !exits(node.statements), executions.last?.suspended == true {
      switchBranches[index].continuingCaseSuspended = true
    }
    return .skipChildren
  }

  override func visit(_ node: SwitchCaseItemSyntax) -> SyntaxVisitorContinueKind {
    walk(node.pattern)
    bindings.append(matchingBindings(node.pattern))
    if let clause = node.whereClause { walk(clause) }
    bindings.removeLast()
    return .skipChildren
  }

  private func matchingBindings(_ pattern: PatternSyntax) -> [String: Binding] {
    let visitor = MatchingPatternNames(viewMode: .sourceAccurate)
    visitor.walk(pattern)
    return Dictionary(uniqueKeysWithValues: visitor.names.map { ($0, .local) })
  }

  override func visitPost(_ node: BreakStmtSyntax) {
    if executions.last?.suspended == true, let destination = switchDestination(of: node) {
      switchBranches[destination].continuingCaseSuspended = true
    }
  }

  private func switchDestination(of statement: BreakStmtSyntax) -> Int? {
    var ancestor = statement.parent
    while let node = ancestor {
      if let label = statement.label {
        if let labeled = node.as(LabeledStmtSyntax.self), labeled.label.text == label.text {
          let branch = labeled.statement.as(ExpressionStmtSyntax.self)?.expression.as(
            SwitchExprSyntax.self)
          return switchBranches.lastIndex { $0.switchID == branch?.id }
        }
      } else if node.is(SwitchExprSyntax.self) {
        return switchBranches.lastIndex { $0.switchID == node.id }
      } else if node.is(WhileStmtSyntax.self) || node.is(ForStmtSyntax.self)
        || node.is(RepeatStmtSyntax.self)
      {
        return nil
      }
      ancestor = node.parent
    }
    return nil
  }

  override func visitPost(_ node: FallThroughStmtSyntax) {
    if !switchBranches.isEmpty, executions.last?.suspended == true {
      switchBranches[switchBranches.count - 1].fallthroughSuspended = true
    }
  }

  private func exits(_ statements: CodeBlockItemListSyntax) -> Bool {
    guard let last = statements.last?.item else { return false }
    if last.is(ReturnStmtSyntax.self) || last.is(ThrowStmtSyntax.self)
      || last.is(FallThroughStmtSyntax.self)
    {
      return true
    }
    if let statement = last.as(BreakStmtSyntax.self) {
      return switchDestination(of: statement) != nil
    }
    if let expression = last.as(ExpressionStmtSyntax.self)?.expression.as(IfExprSyntax.self) {
      return exits(expression)
    }
    if let expression = last.as(IfExprSyntax.self) { return exits(expression) }
    return false
  }

  private func exits(_ branch: IfExprSyntax) -> Bool {
    guard exits(branch.body.statements) else { return false }
    switch branch.elseBody {
    case .codeBlock(let block): return exits(block.statements)
    case .ifExpr(let nested): return exits(nested)
    default: return false
    }
  }

  override func visit(_ node: WhileStmtSyntax) -> SyntaxVisitorContinueKind {
    bindings.append([:])
    return .visitChildren
  }

  override func visitPost(_ node: WhileStmtSyntax) { bindings.removeLast() }

  override func visitPost(_ node: OptionalBindingConditionSyntax) {
    guard !bindings.isEmpty else { return }
    for name in patternNames(node.pattern) { bindings[bindings.count - 1][name] = .local }
  }

  override func visitPost(_ node: MatchingPatternConditionSyntax) {
    guard !bindings.isEmpty else { return }
    bindings[bindings.count - 1].merge(matchingBindings(node.pattern)) { _, new in new }
  }

  override func visitPost(_ node: AwaitExprSyntax) { suspend() }

  override func visit(_ node: ForStmtSyntax) -> SyntaxVisitorContinueKind {
    if node.awaitKeyword != nil { suspend() }
    bindings.append(
      Dictionary(uniqueKeysWithValues: patternNames(node.pattern).map { ($0, .local) }))
    return .visitChildren
  }

  override func visitPost(_ node: ForStmtSyntax) { bindings.removeLast() }

  override func visitPost(_ node: SequenceExprSyntax) {
    guard executions.last?.tracksAwait == true, executions.last?.suspended == true else { return }
    let elements = Array(node.elements)
    guard elements.count >= 3, isAssignment(elements[1]) else { return }
    recordAssignments(elements[0])
  }

  private func recordAssignments(_ target: ExprSyntax) {
    if let tuple = target.as(TupleExprSyntax.self) {
      tuple.elements.forEach { recordAssignments($0.expression) }
    } else if instanceMember(target) != nil {
      violations.append(Syntax(target))
    }
  }

  private func suspend() {
    guard !executions.isEmpty else { return }
    executions[executions.count - 1].suspensionCount += 1
    setSuspended(true)
  }

  private func setSuspended(_ suspended: Bool) {
    guard !executions.isEmpty else { return }
    executions[executions.count - 1].suspended = suspended
  }

  private func instanceMember(_ expression: ExprSyntax) -> String? {
    guard let owner = owners.last ?? nil else { return nil }
    if let explicit = explicitSelfMember(expression) { return explicit }
    if let subscriptCall = expression.as(SubscriptCallExprSyntax.self) {
      return instanceMember(subscriptCall.calledExpression)
    }
    guard let name = expression.as(DeclReferenceExprSyntax.self)?.baseName.text,
      owner.members[name] != nil,
      !bindings.contains(where: { $0[name] != nil })
    else { return nil }
    return name
  }

  private func unspecialized(_ expression: ExprSyntax) -> ExprSyntax {
    expression.as(GenericSpecializationExprSyntax.self)?.expression ?? expression
  }

  private func enclosingCall(of closure: ClosureExprSyntax) -> FunctionCallExprSyntax? {
    var parent = closure.parent
    while let node = parent, node.is(LabeledExprSyntax.self) || node.is(LabeledExprListSyntax.self)
    {
      parent = node.parent
    }
    return parent?.as(FunctionCallExprSyntax.self)
  }

  private func isAssignment(_ expression: ExprSyntax) -> Bool {
    if expression.is(AssignmentExprSyntax.self) { return true }
    guard let op = expression.as(BinaryOperatorExprSyntax.self)?.operator.text else { return false }
    return op.hasSuffix("=") && !["==", "!=", "<=", ">=", "~=", "===", "!=="].contains(op)
  }

  private func explicitSelfMember(_ expression: ExprSyntax) -> String? {
    guard let access = expression.as(MemberAccessExprSyntax.self),
      let base = access.base, ["self", "self?", "self!"].contains(base.trimmedDescription)
    else { return nil }
    return access.declName.baseName.text
  }

  private func isPublisher(_ expression: ExprSyntax) -> Bool {
    if referenceBinding(expression) == .publisher { return true }
    guard let call = expression.as(FunctionCallExprSyntax.self),
      let operation = call.calledExpression.as(MemberAccessExprSyntax.self),
      let base = operation.base,
      [
        "map", "tryMap", "compactMap", "tryCompactMap", "flatMap", "filter", "tryFilter",
        "removeDuplicates", "receive", "subscribe", "eraseToAnyPublisher",
      ].contains(
        operation.declName.baseName.text)
    else { return false }
    return isPublisher(base)
  }

  private func referenceBinding(_ expression: ExprSyntax) -> Binding? {
    let owner = owners.last ?? nil
    if let name = explicitSelfMember(expression) { return owner?.members[name] }
    guard let name = expression.as(DeclReferenceExprSyntax.self)?.baseName.text else { return nil }
    return bindings.reversed().lazy.compactMap { $0[name] }.first ?? owner?.members[name]
  }

  private func binding(for property: PatternBindingSyntax) -> Binding {
    if let type = property.typeAnnotation?.type {
      let binding = Binding(type: type)
      if binding != .local { return binding }
    }
    guard let initializer = property.initializer?.value.as(FunctionCallExprSyntax.self)
    else { return .local }
    let callee = unspecialized(initializer.calledExpression)
    if let constructor = callee.as(DeclReferenceExprSyntax.self) {
      return Binding(typeName: constructor.baseName.text)
    }
    guard let member = callee.as(MemberAccessExprSyntax.self) else { return .local }
    if member.declName.baseName.text == "begin",
      let base = member.base, referenceBinding(base) == .owner
    {
      return .token
    }
    if member.base?.trimmedDescription == "Combine" {
      return Binding(typeName: member.declName.baseName.text)
    }
    return .local
  }

  private func parameters(in list: FunctionParameterListSyntax) -> [String: Binding] {
    var parameters: [String: Binding] = [:]
    for parameter in list {
      parameters[(parameter.secondName ?? parameter.firstName).text] = Binding(type: parameter.type)
    }
    return parameters
  }

  private func patternNames(_ pattern: PatternSyntax) -> Set<String> {
    if let name = pattern.as(IdentifierPatternSyntax.self)?.identifier.text { return [name] }
    if let tuple = pattern.as(TuplePatternSyntax.self) {
      return Set(tuple.elements.flatMap { patternNames($0.pattern) })
    }
    return []
  }
}

private final class MatchingPatternNames: SyntaxVisitor {
  private(set) var names: Set<String> = []

  override func visit(_ node: IdentifierPatternSyntax) -> SyntaxVisitorContinueKind {
    names.insert(node.identifier.text)
    return .skipChildren
  }

  override func visit(_ node: ClosureExprSyntax) -> SyntaxVisitorContinueKind {
    .skipChildren
  }

  override func visit(_ node: CodeBlockSyntax) -> SyntaxVisitorContinueKind {
    .skipChildren
  }
}
