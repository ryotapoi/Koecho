import Foundation
import SwiftParser
import SwiftSyntax

struct SourceRule {
  enum Target: CustomStringConvertible {
    case path(String)
    case name(String, paths: [String])
    case swiftFiles(in: [String], requiring: [String] = [])

    var description: String {
      switch self {
      case .path(let path):
        "path \(path)"
      case .name(let name, let paths):
        "name \(name) in \(paths.joined(separator: ", "))"
      case .swiftFiles(let directories, _):
        "Swift files in \(directories.joined(separator: ", "))"
      }
    }

    func paths(in root: URL) throws -> [String] {
      let fileManager = FileManager.default
      switch self {
      case .path(let path):
        return fileManager.fileExists(atPath: root.appendingPathComponent(path).path) ? [path] : []
      case .name(_, let paths):
        return paths.filter { fileManager.fileExists(atPath: root.appendingPathComponent($0).path) }
      case .swiftFiles(let directories, let requiredPaths):
        for path in requiredPaths where !fileManager.fileExists(atPath: root.appendingPathComponent(path).path) {
          throw SourceRuleFailure("Required source rule target is missing: \(path)")
        }
        return try directories.flatMap { try swiftPaths(below: $0, in: root) }.sorted()
      }
    }

    func matches(in tree: SourceFileSyntax) -> [Syntax] {
      switch self {
      case .path, .swiftFiles:
        [Syntax(tree)]
      case .name(let name, _):
        NamedDeclarations(name: name).find(in: tree)
      }
    }
  }

  let id: String
  let target: Target
  let guards: [SourceGuard]
  var ratchet: String? = nil
  var reportingOnly = false
}

struct SourceRuleFile {
  let tree: SourceFileSyntax
  let relativePath: String
}

struct SourceGuard {
  typealias Check = (_ tree: Syntax, _ relativePath: String) -> [Syntax]

  let id: String
  let message: String
  let prepare: ([SourceRuleFile]) -> Check

  init(id: String, message: String, violations: @escaping Check) {
    self.init(id: id, message: message, prepare: { _ in violations })
  }

  init(id: String, message: String, prepare: @escaping ([SourceRuleFile]) -> Check) {
    self.id = id
    self.message = message
    self.prepare = prepare
  }
}

func swiftPaths(below path: String, in root: URL) throws -> [String] {
  let directory = root.appendingPathComponent(path)
  var isDirectory: ObjCBool = false
  guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory),
    isDirectory.boolValue
  else { return [] }
  let entries = try FileManager.default.contentsOfDirectory(
    at: directory, includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey])
  return try entries.flatMap { entry -> [String] in
    let relativePath = "\(path)/\(entry.lastPathComponent)"
    let properties = try entry.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
    if properties.isDirectory == true {
      return try swiftPaths(below: relativePath, in: root)
    }
    return properties.isRegularFile == true && entry.pathExtension == "swift" ? [relativePath] : []
  }
}

private final class NamedDeclarations: SyntaxAnyVisitor {
  let name: String
  var matches: [Syntax] = []

  init(name: String) {
    self.name = name
    super.init(viewMode: .sourceAccurate)
  }

  func find(in tree: SourceFileSyntax) -> [Syntax] {
    walk(tree)
    return matches
  }

  override func visitAny(_ node: Syntax) -> SyntaxVisitorContinueKind {
    if node.asProtocol(NamedDeclSyntax.self)?.name.text == name {
      matches.append(node)
    }
    return .visitChildren
  }
}

private struct SourceRuleFailure: Error, CustomStringConvertible {
  let description: String

  init(_ description: String) {
    self.description = description
  }
}

struct SourceRuleInput {
  let tree: SourceFileSyntax
  let locations: SourceLocationConverter
  let relativePath: String

  init(_ relativePath: String, in root: URL) throws {
    self.relativePath = relativePath
    let file = root.appendingPathComponent(relativePath)
    tree = Parser.parse(source: try String(contentsOf: file, encoding: .utf8))
    guard !tree.hasError else {
      throw SourceRuleFailure("\(file.path): could not parse Swift source")
    }
    locations = SourceLocationConverter(fileName: file.path, tree: tree)
  }
}

private struct SourceViolation {
  let guardID: String
  let relativePath: String
  let line: Int
  let diagnostic: String
  let ratchetKey: String
}

extension SourceRule {
  fileprivate func violations(in inputs: [SourceRuleInput]) throws -> [SourceViolation] {
    let files = inputs.map { SourceRuleFile(tree: $0.tree, relativePath: $0.relativePath) }
    let checks = guards.map { ($0, $0.prepare(files)) }
    var matched = false
    var findings: [SourceViolation] = []
    for input in inputs {
      let matches = target.matches(in: input.tree)
      matched = matched || !matches.isEmpty
      for match in matches {
        for (check, violations) in checks {
          for node in violations(match, input.relativePath) {
            let location = input.locations.location(for: node.positionAfterSkippingLeadingTrivia)
            findings.append(
              SourceViolation(
                guardID: check.id,
                relativePath: input.relativePath,
                line: location.line,
                diagnostic:
                  "\(location.file):\(location.line):\(location.column): \(id)/\(check.id): \(check.message)",
                ratchetKey: ratchetKey(for: node, relativePath: input.relativePath)
              ))
          }
        }
      }
    }
    guard matched else {
      throw SourceRuleFailure("\(id): no target matched \(target)")
    }
    return findings
  }
}

private func ratchetKey(for node: Syntax, relativePath: String) -> String {
  var declarations: [String] = []
  var ancestor = node.parent
  while let next = ancestor {
    if let named = next.asProtocol(NamedDeclSyntax.self) {
      declarations.append(named.name.text)
    } else if let extended = next.as(ExtensionDeclSyntax.self) {
      declarations.append(extended.extendedType.trimmedDescription)
    }
    ancestor = next.parent
  }
  return [relativePath, declarations.reversed().joined(separator: "."), node.trimmedDescription]
    .joined(separator: " | ")
}

private struct ViolationFixture: Decodable {
  let guardID: String
  let mutation: String
  let fixture: String
  let diagnosticLines: [Int]?
  let supportingFiles: [String]?
}

extension SourceRule {
  fileprivate func verifyFixtures(in directory: URL) throws -> [String] {
    let table = directory.appendingPathComponent("conditions.json")
    let rows = try JSONDecoder().decode([ViolationFixture].self, from: Data(contentsOf: table))
    let expected = Set(rows.map(\.guardID))
    guard !rows.isEmpty, expected.count == rows.count,
      Set(rows.map(\.mutation)).count == rows.count,
      Set(rows.map(\.fixture)).count == rows.count
    else {
      throw SourceRuleFailure(
        "\(table.path): each row must name a distinct guard, mutation and fixture")
    }
    let guardIDs = Set(guards.map(\.id))
    guard guardIDs.count == guards.count else {
      throw SourceRuleFailure("\(id): registered guards must have distinct IDs")
    }
    let missingRows = guardIDs.subtracting(expected).sorted()
    guard missingRows.isEmpty else {
      throw SourceRuleFailure(
        "\(id): guards missing from conditions.json: \(missingRows.joined(separator: ", "))")
    }

    var verified: Set<String> = []
    var problems: [String] = []
    for row in rows {
      do {
        let files = [row.fixture] + (row.supportingFiles ?? [])
        let inputs = try files.map { try SourceRuleInput($0, in: directory) }
        let findings = try violations(in: inputs)
        let unexpected = findings.filter { $0.relativePath != row.fixture }
        guard unexpected.isEmpty else {
          problems += unexpected.map(\.diagnostic)
          continue
        }
        let detected = Set(findings.map(\.guardID))
        if detected == [row.guardID] {
          let detectedLines = findings.map(\.line).sorted()
          if let expectedLines = row.diagnosticLines,
            detectedLines != expectedLines.sorted()
          {
            problems.append(
              "\(id)/\(row.guardID): \(row.fixture) expected diagnostic lines \(expectedLines), detected \(detectedLines)"
            )
            continue
          }
          verified.insert(row.guardID)
        } else {
          let actual = detected.isEmpty ? "none" : detected.sorted().joined(separator: ", ")
          problems.append(
            "\(id)/\(row.guardID): \(row.fixture) expected only \(row.guardID), detected \(actual)")
        }
      } catch {
        problems.append("\(id)/\(row.guardID): \(row.fixture): \(error)")
      }
    }

    let unverified = expected.subtracting(verified).sorted()
    if !unverified.isEmpty {
      problems.append("\(id): unverified fixture rows: \(unverified.joined(separator: ", "))")
    }
    return problems
  }
}

func checkSourceRules(_ rules: [SourceRule], root: URL, externalFixtureRules: Set<String>) throws
  -> [String]
{
  let fixtures = root.appendingPathComponent("scripts/testdata/source-rule-violations")
  let ruleIDs = Set(rules.map(\.id))
  guard ruleIDs.count == rules.count else {
    throw SourceRuleFailure("Registered source rules must have distinct IDs")
  }
  let fileManager = FileManager.default
  if fileManager.fileExists(atPath: fixtures.path) {
    let directories = try fileManager.contentsOfDirectory(
      at: fixtures, includingPropertiesForKeys: [.isDirectoryKey])
    let fixtureRules = try directories.filter {
      try $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
    }
    let registeredFixtureRules = ruleIDs.union(externalFixtureRules)
    let unregistered = Set(fixtureRules.map(\.lastPathComponent)).subtracting(
      registeredFixtureRules
    ).sorted()
    guard unregistered.isEmpty else {
      throw SourceRuleFailure(
        "Fixture directories without a registered rule: \(unregistered.joined(separator: ", "))")
    }
  }

  var problems: [String] = []
  for rule in rules {
    problems += try rule.verifyFixtures(in: fixtures.appendingPathComponent(rule.id))
    guard !rule.reportingOnly else { continue }
    let inputs = try rule.target.paths(in: root).map { try SourceRuleInput($0, in: root) }
    let findings = try rule.violations(in: inputs)
    if let ratchet = rule.ratchet {
      let path = root.appendingPathComponent(ratchet)
      let allowed = try String(contentsOf: path, encoding: .utf8)
        .split(separator: "\n").map(String.init)
      var remaining = Dictionary(grouping: allowed, by: { $0 }).mapValues(\.count)
      for finding in findings {
        if let count = remaining[finding.ratchetKey], count > 0 {
          remaining[finding.ratchetKey] = count - 1
        } else {
          problems.append("\(finding.diagnostic) [\(finding.ratchetKey)]")
        }
      }
      for (key, count) in remaining.sorted(by: { $0.key < $1.key }) where count > 0 {
        problems.append("\(rule.id): remove \(count) obsolete ratchet entries for \(key)")
      }
    } else {
      problems += findings.map(\.diagnostic)
    }
  }
  return problems
}
