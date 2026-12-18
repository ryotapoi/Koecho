import SwiftParser
import SwiftSyntax

let localizationRule = SourceRule(
  id: "SR7",
  target: .swiftFiles(in: ["Koecho", "Packages/KoechoKit/Sources"]),
  guards: [
    SourceGuard(
      id: "package-display-literal",
      message: "Move display wording to a localized string in the app."
    ) { tree, path in
      guard path.hasPrefix("Packages/KoechoKit/Sources/") else { return [] }
      let visitor = PackageDisplayLiterals(viewMode: .sourceAccurate)
      visitor.walk(tree)
      return visitor.violations
    },
    SourceGuard(
      id: "non-latin-key",
      message: "Use Latin letters in localization keys and put translations in the string catalog."
    ) { tree, path in
      guard path.hasPrefix("Koecho/") else { return [] }
      let visitor = NonLatinLocalizationKeys(viewMode: .sourceAccurate)
      visitor.walk(tree)
      return visitor.violations
    },
  ]
)

private final class PackageDisplayLiterals: SyntaxVisitor {
  private static let propertyNames: Set<String> = [
    "errorMessage", "voiceEngineStatus", "voiceInputNotice", "downloadError", "downloadErrorDetail",
  ]

  var violations: [Syntax] = []

  override func visit(_ declaration: VariableDeclSyntax) -> SyntaxVisitorContinueKind {
    guard declaration.parent?.is(MemberBlockItemSyntax.self) == true else { return .visitChildren }
    for binding in declaration.bindings {
      recordLiteral(
        binding.initializer?.value,
        assignedTo: binding.pattern.as(IdentifierPatternSyntax.self)?.identifier)
    }
    return .visitChildren
  }

  override func visit(_ sequence: SequenceExprSyntax) -> SyntaxVisitorContinueKind {
    let elements = sequence.elements
    guard elements.count == 3, elements.dropFirst().first?.is(AssignmentExprSyntax.self) == true,
      let target = elements.first
    else { return .visitChildren }

    let name =
      target.as(DeclReferenceExprSyntax.self)?.baseName
      ?? target.as(MemberAccessExprSyntax.self)?.declName.baseName
    recordLiteral(elements.last, assignedTo: name)
    return .visitChildren
  }

  private func recordLiteral(_ expression: ExprSyntax?, assignedTo name: TokenSyntax?) {
    guard let name, Self.propertyNames.contains(name.text),
      let literal = expression?.as(StringLiteralExprSyntax.self)
    else { return }
    violations.append(Syntax(literal))
  }
}

private final class NonLatinLocalizationKeys: SyntaxVisitor {
  private static let titleInitializers: Set<String> = [
    "Button", "ContentUnavailableView", "GroupBox", "Label", "LabeledContent", "Menu",
    "MenuBarExtra", "Picker", "ProgressView", "Section", "SecureField", "Text", "TextField",
    "Toggle", "Window", "WindowGroup",
  ]
  private static let titleModifiers: Set<String> = [
    "accessibilityHint", "accessibilityLabel", "alert", "confirmationDialog", "help",
    "navigationTitle",
  ]
  private static let keyInitializers: Set<String> = [
    "LocalizedStringKey", "LocalizedStringResource", "NSLocalizedString",
  ]

  private static let nonLatinLetter = #/[\p{Letter}--\p{Script_Extensions=Latin}]/#

  var violations: [Syntax] = []

  override func visit(_ call: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
    guard let argument = call.arguments.first, isKeyArgument(argument, of: call.calledExpression),
      let literal = argument.expression.as(StringLiteralExprSyntax.self)
    else { return .visitChildren }

    let hasNonLatinLetter = literal.segments.contains { segment in
      guard case .stringSegment = segment else { return false }
      let fixedPart = literal.with(\.segments, StringLiteralSegmentListSyntax([segment]))
      return fixedPart.representedLiteralValue?.contains(Self.nonLatinLetter) == true
    }
    if hasNonLatinLetter {
      violations.append(Syntax(literal))
    }
    return .visitChildren
  }

  private func isKeyArgument(_ argument: LabeledExprSyntax, of callee: ExprSyntax) -> Bool {
    let reference = callee.as(DeclReferenceExprSyntax.self)
    let member = callee.as(MemberAccessExprSyntax.self)
    let name = reference?.baseName.text ?? member?.declName.baseName.text
    guard let name else { return false }

    let module = member?.base?.as(DeclReferenceExprSyntax.self)?.baseName.text
    if name == "String", reference != nil || module == "Swift" {
      return argument.label?.text == "localized"
    }
    guard argument.label == nil else { return false }
    return ((reference != nil || module == "SwiftUI") && Self.titleInitializers.contains(name))
      || Self.titleModifiers.contains(name)
      || ((reference != nil || module == "SwiftUI" || module == "Foundation")
        && Self.keyInitializers.contains(name))
  }
}
