import AppKit
import KoechoCore

enum ScriptPresentation {
  static func label(for script: Script) -> String {
    script.displayName
  }

  static func symbolName(for script: Script) -> String {
    if let display = script.display { return display.symbolName }
    guard let feature = script.builtin?.feature else {
      return script.requiresPrompt ? "text.bubble.fill" : "play.fill"
    }

    switch feature {
    case .decreaseIndent:
      return "decrease.indent"
    case .increaseIndent:
      return "increase.indent"
    case .blockQuote:
      return "text.quote"
    }
  }

  static func identification(for script: Script) -> String {
    let label = label(for: script)
    if !label.isEmpty { return label }
    let symbol = symbolName(for: script)
    if !symbol.isEmpty { return symbol }
    return script.builtin?.displayName ?? script.name
  }

  static func renaming(_ script: Script, to name: String) -> Script? {
    guard let display = validatedDisplay(name: name, symbolName: symbolName(for: script)),
      display.name != label(for: script)
    else { return nil }

    var updated = script
    if script.display != nil {
      updated.display?.name = display.name
    } else if script.kind == .custom {
      updated.name = display.name
    } else {
      updated.display = display
    }
    return updated
  }

  static func selectingSymbol(_ symbolName: String, name: String, for script: Script) -> Script? {
    guard let display = validatedDisplay(name: name, symbolName: symbolName),
      display != script.display
    else { return nil }

    var updated = script
    updated.display = display
    return updated
  }

  static func validatedDisplay(name: String, symbolName: String) -> Script.Display? {
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    let symbolName = symbolName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty || !symbolName.isEmpty else { return nil }
    guard symbolName.isEmpty || isAvailableSymbol(symbolName) else {
      return nil
    }
    return Script.Display(name: name, symbolName: symbolName)
  }

  static func isAvailableSymbol(_ name: String) -> Bool {
    NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil
  }
}
