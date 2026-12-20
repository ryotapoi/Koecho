import SwiftParser
import SwiftSyntax

let rejectedImplementationRule = SourceRule(
  id: "SR8a",
  target: .swiftFiles(in: ["Koecho", "Packages/KoechoKit/Sources"]),
  guards: [
    SourceGuard(
      id: "settings-scene",
      message: "Use the app's settings Window."
    ) { tree, _ in
      findCalls(in: tree) { call in
        globalReferenceName(initializerType(call.calledExpression), modules: "SwiftUI")
          == "Settings"
          && (call.arguments.first?.label?.text == "content"
            || (call.arguments.isEmpty && call.trailingClosure != nil))
      }
    },
    SourceGuard(
      id: "text-editor",
      message: "Use the app's own NSTextView."
    ) { tree, _ in
      findCalls(in: tree) {
        globalReferenceName(initializerType($0.calledExpression), modules: "SwiftUI")
          == "TextEditor"
      }
    },
    SourceGuard(
      id: "swizzling",
      message: "Use the app's own NSTextView to customize editor behavior."
    ) { tree, _ in
      let runtimeNames: Set<String> = ["method_exchangeImplementations", "object_setClass"]
      return findCalls(in: tree) { call in
        guard let name = globalReferenceName(call.calledExpression, modules: "ObjectiveC") else {
          return false
        }
        return runtimeNames.contains(name)
      }
    },
    SourceGuard(
      id: "start-dictation-selector",
      message: "Use SpeechAnalyzer for dictation."
    ) { tree, _ in
      let visitor = StartDictationSelectors(viewMode: .sourceAccurate)
      visitor.walk(tree)
      return visitor.violations
    },
  ]
)

let audioMeteringRule = SourceRule(
  id: "SR8a-install-tap",
  target: .path("Packages/KoechoKit/Sources/KoechoPlatform/AudioInputLevelMonitor.swift"),
  guards: [
    SourceGuard(
      id: "install-tap",
      message: "Use AUHAL for audio input level monitoring."
    ) { tree, _ in
      findCalls(in: tree) { referenceName($0.calledExpression) == "installTap" }
    }
  ]
)

let shortcutRecordingRule = SourceRule(
  id: "SR8b-shortcut-recording",
  target: .path("Koecho/ShortcutKeyRecorder.swift"),
  guards: [
    rejectedReferences(
      id: "shortcut-event-handling",
      names: ["addLocalMonitorForEvents", "onKeyPress"],
      message: "Use performKeyEquivalent to record shortcuts."
    )
  ]
)

let outputVolumeDuckingRule = SourceRule(
  id: "SR8b-output-volume-ducking",
  target: .path("Packages/KoechoKit/Sources/KoechoPlatform/OutputVolumeDucker.swift"),
  guards: [
    rejectedReferences(
      id: "audio-device-manager",
      names: ["AudioDeviceManager"],
      message: "Use OutputVolumeDucker's own CoreAudio helpers scoped to output devices."
    )
  ]
)

let scriptReorderingRule = SourceRule(
  id: "SR8b-script-reordering",
  target: .path("Koecho/ScriptManagementView.swift"),
  guards: [
    rejectedReferences(
      id: "script-reorder-modifiers",
      names: ["reorderContainer", "reorderable"],
      message: "Use onMove for script reordering."
    )
  ]
)

let modifierTapTimingRule = SourceRule(
  id: "SR8b-modifier-tap-timing",
  target: .path("Packages/KoechoKit/Sources/KoechoCore/ModifierTapDetector.swift"),
  guards: [
    rejectedReferences(
      id: "modifier-tap-scheduling",
      names: ["Timer", "DispatchQueue", "Task"],
      message: "Keep scheduling in HotkeyService and pass time into ModifierTapDetector."
    )
  ]
)

private func rejectedReferences(
  id: String, names: Set<String>, message: String
) -> SourceGuard {
  SourceGuard(id: id, message: message) { tree, _ in
    let visitor = RejectedReferences(names: names)
    visitor.walk(tree)
    return visitor.violations
  }
}

private final class RejectedReferences: SyntaxVisitor {
  private let names: Set<String>
  var violations: [Syntax] = []

  init(names: Set<String>) {
    self.names = names
    super.init(viewMode: .sourceAccurate)
  }

  override func visit(_ node: DeclReferenceExprSyntax) -> SyntaxVisitorContinueKind {
    record(node.baseName)
  }

  override func visit(_ node: IdentifierTypeSyntax) -> SyntaxVisitorContinueKind {
    record(node.name)
  }

  override func visit(_ node: MemberTypeSyntax) -> SyntaxVisitorContinueKind {
    record(node.name)
  }

  private func record(_ name: TokenSyntax) -> SyntaxVisitorContinueKind {
    if let identifier = name.identifier, names.contains(identifier.name) {
      violations.append(Syntax(name))
    }
    return .visitChildren
  }
}

private func referenceName(_ expression: ExprSyntax) -> String? {
  expression.as(DeclReferenceExprSyntax.self)?.baseName.identifier?.name
    ?? expression.as(MemberAccessExprSyntax.self)?.declName.baseName.identifier?.name
}

private func initializerType(_ callee: ExprSyntax) -> ExprSyntax {
  var type = callee
  if let initializer = callee.as(MemberAccessExprSyntax.self),
    initializer.declName.baseName.text == "init", let base = initializer.base
  {
    type = base
  }
  return type.as(GenericSpecializationExprSyntax.self)?.expression ?? type
}

private func globalReferenceName(_ expression: ExprSyntax, modules: String...) -> String? {
  if let reference = expression.as(DeclReferenceExprSyntax.self) {
    return reference.baseName.identifier?.name
  }
  guard let member = expression.as(MemberAccessExprSyntax.self),
    let module = member.base?.as(DeclReferenceExprSyntax.self)?.baseName.identifier?.name,
    modules.contains(module)
  else { return nil }
  return member.declName.baseName.identifier?.name
}

private func findCalls(
  in tree: Syntax, where matches: @escaping (FunctionCallExprSyntax) -> Bool
) -> [Syntax] {
  let visitor = MatchingCalls(matches: matches)
  visitor.walk(tree)
  return visitor.violations
}

private final class MatchingCalls: SyntaxVisitor {
  private let matches: (FunctionCallExprSyntax) -> Bool
  var violations: [Syntax] = []

  init(matches: @escaping (FunctionCallExprSyntax) -> Bool) {
    self.matches = matches
    super.init(viewMode: .sourceAccurate)
  }

  override func visit(_ call: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
    if matches(call) {
      violations.append(Syntax(call))
    }
    return .visitChildren
  }
}

private final class StartDictationSelectors: SyntaxVisitor {
  var violations: [Syntax] = []

  override func visit(_ expansion: MacroExpansionExprSyntax) -> SyntaxVisitorContinueKind {
    guard expansion.macroName.text == "selector", let argument = expansion.arguments.first,
      argument.label == nil
    else { return .visitChildren }

    let reference =
      argument.expression.as(FunctionCallExprSyntax.self)?.calledExpression
      ?? argument.expression
    record(expansion, selectorName: referenceName(reference))
    return .visitChildren
  }

  override func visit(_ call: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
    let isSelectorInitializer =
      globalReferenceName(
        initializerType(call.calledExpression), modules: "ObjectiveC", "Foundation")
      == "Selector"
    let isSelectorFunction =
      globalReferenceName(call.calledExpression, modules: "Foundation") == "NSSelectorFromString"
    guard isSelectorInitializer || isSelectorFunction,
      var argument = call.arguments.first?.expression
    else { return .visitChildren }

    while let tuple = argument.as(TupleExprSyntax.self), tuple.elements.count == 1,
      let element = tuple.elements.first, element.label == nil, element.trailingComma == nil
    {
      argument = element.expression
    }
    let literal = argument.as(StringLiteralExprSyntax.self)
    record(call, selectorName: literal?.representedLiteralValue)
    return .visitChildren
  }

  private func record(_ node: some ExprSyntaxProtocol, selectorName: String?) {
    if selectorName == "startDictation" || selectorName == "startDictation:" {
      violations.append(Syntax(node))
    }
  }
}
