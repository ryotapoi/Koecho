import SwiftParser
import SwiftSyntax

let productionDirectories = ["Koecho", "Packages/KoechoKit/Sources"]
let testDirectories = ["KoechoTests", "Packages/KoechoKit/Tests"]
private let compositionRoots: Set = ["Koecho/KoechoApp.swift", "Koecho/HostedTestDefaults.swift"]
private let testDefaultsPath = "Packages/KoechoKit/Tests/KoechoTestSupport/TemporaryDefaultsSuite.swift"
private let loggerSubsystemPath = "Packages/KoechoKit/Sources/KoechoCore/LoggerSubsystem.swift"

let productionSettingsRule = SourceRule(
  id: "SR1",
  target: .swiftFiles(in: productionDirectories + testDirectories),
  guards: [
    settingsGuard(
      "explicit-standard", "Use UserDefaults injected by the composition root or an isolated test suite."
    ) { node in
      guard let access = node.as(MemberAccessExprSyntax.self), access.declName.baseName.text == "standard",
        let base = access.base
      else { return false }

      if base.as(DeclReferenceExprSyntax.self)?.baseName.text == "UserDefaults" {
        return true
      }
      let qualified = base.as(MemberAccessExprSyntax.self)
      return qualified?.declName.baseName.text == "UserDefaults"
        && qualified?.base?.as(DeclReferenceExprSyntax.self)?.baseName.text == "Foundation"
    },
    settingsGuard(
      "default-standard", "Require an injected UserDefaults parameter with no .standard default."
    ) { node in
      isImplicitStandard(node.as(FunctionParameterSyntax.self)?.defaultValue?.value)
    },
    settingsGuard(
      "argument-standard", "Pass the injected UserDefaults instance or an isolated test suite."
    ) { node in
      guard let argument = node.as(LabeledExprSyntax.self),
        argument.parent?.parent?.is(FunctionCallExprSyntax.self) == true
      else { return false }
      return isImplicitStandard(argument.expression)
    },
    settingsGuard(
      "fixed-identity", "Derive storage paths from the runtime bundle identifier and inject them."
    ) { node, path in
      guard !testDirectories.contains(where: { path.hasPrefix($0 + "/") }),
        let literal = node.as(StringLiteralExprSyntax.self)
      else { return false }
      let prefix = literal.representedLiteralValue
        ?? literal.segments.first?.as(StringSegmentSyntax.self)?.content.text
      return prefix?.hasPrefix("com.ryotapoi") == true && !isLoggerSubsystem(literal, path: path)
    },
    settingsGuard(
      "test-suite-name",
      "Open test settings with TemporaryDefaultsSuite. A suite named here is left in ~/Library/Preferences."
    ) { node, path in
      guard path != testDefaultsPath, testDirectories.contains(where: { path.hasPrefix($0 + "/") }),
        let call = node.as(FunctionCallExprSyntax.self), call.arguments.first?.label?.text == "suiteName"
      else { return false }
      let callee = call.calledExpression.trimmedDescription
      return callee.hasSuffix("UserDefaults") || callee.hasSuffix(".init")
    },
    settingsGuard(
      "frame-autosave", "Configure frame autosaving in KoechoApp and inject the frame setup."
    ) { node in
      node.as(DeclReferenceExprSyntax.self)?.baseName.text == "setFrameAutosaveName"
    },
  ])

private func isImplicitStandard(_ expression: ExprSyntax?) -> Bool {
  guard let access = expression?.as(MemberAccessExprSyntax.self) else { return false }
  return access.base == nil && access.declName.baseName.text == "standard"
}

private func isLoggerSubsystem(_ literal: StringLiteralExprSyntax, path: String) -> Bool {
  guard path == loggerSubsystemPath,
    let binding = literal.parent?.parent?.as(PatternBindingSyntax.self),
    binding.pattern.as(IdentifierPatternSyntax.self)?.identifier.text == "koechoSubsystem",
    let declaration = binding.parent?.parent?.as(VariableDeclSyntax.self),
    let loggerExtension = declaration.parent?.parent?.parent?.parent?.as(ExtensionDeclSyntax.self)
  else { return false }
  return loggerExtension.extendedType.as(IdentifierTypeSyntax.self)?.name.text == "Logger"
}

private func settingsGuard(
  _ id: String, _ message: String, matches: @escaping (Syntax, String) -> Bool
) -> SourceGuard {
  SourceGuard(id: id, message: message) { tree, path in
    guard !compositionRoots.contains(path) else { return [] }
    let visitor = SettingsViolations { matches($0, path) }
    visitor.walk(tree)
    return visitor.violations
  }
}

private func settingsGuard(
  _ id: String, _ message: String, matches: @escaping (Syntax) -> Bool
) -> SourceGuard {
  settingsGuard(id, message) { node, _ in matches(node) }
}

private final class SettingsViolations: SyntaxAnyVisitor {
  let matches: (Syntax) -> Bool
  private(set) var violations: [Syntax] = []

  init(matches: @escaping (Syntax) -> Bool) {
    self.matches = matches
    super.init(viewMode: .sourceAccurate)
  }

  override func visitAny(_ node: Syntax) -> SyntaxVisitorContinueKind {
    if matches(node) {
      violations.append(node)
    }
    return .visitChildren
  }
}
