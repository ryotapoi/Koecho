import Foundation
import SwiftParser
import SwiftSyntax

private let formalModels = ["VoiceInput"]
private let eventOwners = ["InputPanelState", "VoiceSessionState"]
private let fullyLinkedEventOwners = ["VoiceSessionState"]
private let stepGroups: Set<String> = ["PanelStep", "RecognizerStep"]

private final class FormalDeclarations: SyntaxAnyVisitor {
  private(set) var names: Set<String> = []
  private(set) var eventEnums: Set<String> = []
  private(set) var events: Set<String> = []

  init() {
    super.init(viewMode: .sourceAccurate)
  }

  override func visitAny(_ node: Syntax) -> SyntaxVisitorContinueKind {
    if node.asProtocol(DeclGroupSyntax.self) != nil,
      let named = node.asProtocol(NamedDeclSyntax.self),
      let name = qualified(named.name.text, at: node)
    {
      names.insert(name)
      if node.is(EnumDeclSyntax.self),
        eventOwners.contains(where: { name == "\($0).Action" })
      {
        eventEnums.insert(name)
      }
    }
    if let function = node.as(FunctionDeclSyntax.self),
      let name = qualified(function.name.text, at: node)
    {
      names.insert(name)
    }
    if node.is(InitializerDeclSyntax.self), let name = qualified("init", at: node) {
      names.insert(name)
    }
    if let cases = node.as(EnumCaseDeclSyntax.self), let scope = typeScope(of: node),
      let owner = eventOwners.first(where: { scope == "\($0).Action" })
    {
      events.formUnion(cases.elements.map { "\(owner).\($0.name.text)" })
    }
    return .visitChildren
  }

  private func qualified(_ name: String, at node: Syntax) -> String? {
    typeScope(of: node).map { $0.isEmpty ? name : "\($0).\(name)" }
  }

  private func typeScope(of node: Syntax) -> String? {
    for ancestor in sequence(first: node, next: \.parent).dropFirst() {
      if ancestor.is(CodeBlockSyntax.self) || ancestor.is(ClosureExprSyntax.self) { return nil }
      if let extensionDecl = ancestor.as(ExtensionDeclSyntax.self) {
        return extensionDecl.extendedType.trimmedDescription
      }
      if ancestor.asProtocol(DeclGroupSyntax.self) != nil,
        let type = ancestor.asProtocol(NamedDeclSyntax.self)
      {
        return qualified(type.name.text, at: ancestor)
      }
    }
    return ""
  }
}

private struct FormalLinkInputError: Error, CustomStringConvertible {
  let description: String

  init(_ description: String) {
    self.description = description
  }
}

func formalNextActions(_ source: String, model: String) throws -> Set<String> {
  let withoutComments = source.replacing(
    #/"(?:\\.|[^"\\])*"|\\\*[^\n]*|\(\*(?:[^*]|\*(?!\)))*\*\)/#,
    with: { $0.output.hasPrefix("\"") ? String($0.output) : "" })
  let groups = try alternatives(of: "Next", in: withoutComments, model: model)
  guard groups == stepGroups else {
    throw FormalLinkInputError("\(model).tla: expected Next to be \(stepGroups.sorted().joined(separator: #" \/ "#))")
  }
  return try groups.reduce(into: []) { actions, group in
    actions.formUnion(try alternatives(of: group, in: withoutComments, model: model))
  }
}

private func alternatives(of definition: String, in source: String, model: String) throws -> Set<String> {
  guard let start = source.firstMatch(of: try Regex("(?m)^\(definition)[ \\t]*==")) else {
    throw FormalLinkInputError("\(model).tla: missing \(definition) definition")
  }
  let rest = source[start.range.upperBound...]
  let end = rest.firstMatch(of: #/(?m)^[A-Za-z_]\w*(?:\([^\n]*\))?[ \t]*==|^====+/#)
  let body = rest[..<(end?.range.lowerBound ?? rest.endIndex)]
  let tokens = body.matches(of: #/"(?:\\.|[^"\\])*"|\\/|\\[EA]\b|<<|>>|[A-Za-z_]\w*|\S/#)
    .map { String($0.output) }
  let brackets = ["(": ")", "[": "]", "{": "}", "<<": ">>"]
  var closers: [String] = []
  var alternative: [String] = []
  var alternatives: [[String]] = []
  for token in tokens {
    if closers.isEmpty && token == #"\/"# {
      if !alternative.isEmpty { alternatives.append(alternative) }
      alternative = []
    } else {
      if closers.isEmpty { alternative.append(token) }
      if let closer = brackets[token] {
        closers.append(closer)
      } else if brackets.values.contains(token) {
        guard closers.popLast() == token else {
          throw FormalLinkInputError("\(model).tla: unbalanced brackets in \(definition)")
        }
      }
    }
  }
  guard closers.isEmpty, !alternative.isEmpty else {
    throw FormalLinkInputError("\(model).tla: incomplete \(definition) definition")
  }
  alternatives.append(alternative)
  return try Set(alternatives.map { branch in
    var expression = branch[...]
    while let first = expression.first, [#"\E"#, #"\A"#].contains(first) {
      guard let colon = expression.firstIndex(of: ":") else {
        throw FormalLinkInputError("\(model).tla: missing quantifier body in \(definition)")
      }
      expression = expression.suffix(from: expression.index(after: colon))
    }
    guard let name = expression.first, name.wholeMatch(of: #/[A-Za-z_]\w*/#) != nil,
      expression.count == 1 || Array(expression.dropFirst()) == ["("]
    else { throw FormalLinkInputError("\(model).tla: expected an action in \(definition): \(branch.joined(separator: " "))") }
    return name
  })
}

func formalLinkProblems(
  table: String, models: [String: Set<String>], sources: [SourceFileSyntax]
) throws -> [String] {
  let declarations = FormalDeclarations()
  for source in sources { declarations.walk(source) }

  let lines = table.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
  guard lines.first == "model\taction\tswift\tevents" else {
    throw FormalLinkInputError("links.tsv: expected header: model, action, swift, events")
  }

  var problems: [String] = []
  var linkedActions: [String: Set<String>] = [:]
  var linkedEvents: Set<String> = []
  for (index, row) in lines.enumerated().dropFirst() where !row.isEmpty {
    let columns = row.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
    guard columns.count == 4, !columns.contains(where: { $0.allSatisfy(\.isWhitespace) }) else {
      throw FormalLinkInputError("links.tsv:\(index + 1): expected four nonempty fields")
    }
    let model = columns[0]
    let action = columns[1]
    let location = "links.tsv:\(index + 1)"
    if !linkedActions[model, default: []].insert(action).inserted {
      problems.append("\(location): duplicate action \(model).\(action)")
    }
    if columns[2] != "-" {
      for name in columns[2].split(separator: " ").map(String.init)
      where !declarations.names.contains(name) {
        problems.append("\(location): unknown Swift declaration \(name)")
      }
    }
    if columns[3] != "-" {
      linkedEvents.formUnion(columns[3].split(separator: " ").map(String.init))
    }
  }

  for model in Set(models.keys).union(linkedActions.keys).sorted() {
    let expected = models[model, default: []]
    let actual = linkedActions[model, default: []]
    problems += expected.subtracting(actual).sorted().map { "links.tsv: missing action \(model).\($0)" }
    problems += actual.subtracting(expected).sorted().map { "links.tsv: unknown action \(model).\($0)" }
  }
  for owner in eventOwners {
    if !declarations.eventEnums.contains("\(owner).Action") {
      problems.append("links.tsv: missing Swift event enum \(owner).Action")
    }
    if !declarations.names.contains("\(owner).transition") {
      problems.append("links.tsv: missing Swift transition \(owner).transition")
    }
  }
  let requiredEvents = declarations.events.filter { event in
    fullyLinkedEventOwners.contains { event.hasPrefix("\($0).") }
  }
  problems += requiredEvents.subtracting(linkedEvents).sorted().map { "links.tsv: missing event \($0)" }
  problems += linkedEvents.subtracting(declarations.events).sorted().map { "links.tsv: unknown event \($0)" }
  return problems
}

func checkFormalLinks(root: URL) throws -> [String] {
  let directory = root.appendingPathComponent("specs/input-panel")
  let table = try String(contentsOf: directory.appendingPathComponent("links.tsv"), encoding: .utf8)
  var models: [String: Set<String>] = [:]
  for model in formalModels {
    let source = try String(contentsOf: directory.appendingPathComponent("\(model).tla"), encoding: .utf8)
    models[model] = try formalNextActions(source, model: model)
  }
  let sourcePaths = try ["Koecho", "Packages/KoechoKit/Sources"].flatMap {
    try swiftPaths(below: $0, in: root)
  }
  let sources = try sourcePaths.map { try SourceRuleInput($0, in: root).tree }
  return try formalLinkProblems(table: table, models: models, sources: sources)
}
