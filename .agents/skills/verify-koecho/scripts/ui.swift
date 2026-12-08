import AppKit
import ApplicationServices
import CoreGraphics

private struct UIError: Error, CustomStringConvertible {
  let description: String
  init(_ description: String) { self.description = description }
}

private enum MenuItem: String {
  case list, settings, panel, cancel, quit

  var titles: [String] {
    switch self {
    case .list: []
    case .settings: ["Settings...", "Settings…", "設定...", "設定…"]
    case .panel: ["Open Input Panel", "入力パネルを開く"]
    case .cancel: ["Cancel Input", "入力をキャンセル"]
    case .quit: ["Quit Koecho", "Koecho を終了"]
    }
  }
}

private enum Key: String {
  case rightShift = "right-shift"
  case text, confirm, escape
}

@MainActor
private struct VerificationApp {
  let running: NSRunningApplication
  let bundleID: String
  let root: AXUIElement

  init(pid: pid_t, path: String, bundleID: String) throws {
    let matches = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
    guard let running = matches.first, matches.count == 1, running.processIdentifier == pid,
      running.bundleURL?.resolvingSymlinksInPath().path
        == URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    else { throw UIError("Expected exactly one running verification app at the owned PID and path") }
    guard AXIsProcessTrusted() else { throw UIError("AXIsProcessTrusted=false") }
    self.running = running
    self.bundleID = bundleID
    root = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(root, 1)
  }

  var windows: [AXUIElement] {
    children(root, attribute: kAXWindowsAttribute)
  }

  func state() throws {
    let (status, value) = read(root, kAXWindowsAttribute)
    guard status == .success else { throw UIError("AXWindows: \(status.rawValue)") }
    let windowInfo = (value as? [AXUIElement] ?? []).map {
      ["title": string($0, kAXTitleAttribute), "subrole": string($0, kAXSubroleAttribute)]
    }
    let data = try JSONSerialization.data(withJSONObject: windowInfo, options: [.sortedKeys])
    print(String(decoding: data, as: UTF8.self))
  }

  func menu(_ item: MenuItem) throws {
    let (status, value) = read(root, kAXExtrasMenuBarAttribute)
    guard status == .success, let extras = element(value) else {
      throw UIError("AXExtrasMenuBar: \(status.rawValue)")
    }
    let icons = children(extras).filter { string($0, kAXRoleAttribute) == kAXMenuBarItemRole }
    if item == .list {
      for icon in icons {
        print([string(icon, kAXTitleAttribute), string(icon, kAXDescriptionAttribute)]
          .filter { !$0.isEmpty }.joined(separator: " | "))
      }
      return
    }
    guard icons.count == 1, let icon = icons.first else {
      throw UIError("Expected one verification status item, found \(icons.count)")
    }
    let opening = press(icon)
    guard opening == .success || opening == .cannotComplete else {
      throw UIError("AXPress status item: \(opening.rawValue)")
    }

    var menus: [AXUIElement] = []
    for _ in 0..<5 {
      menus = children(icon)
      if let entry = menus.flatMap({ children($0) }).first(where: {
        item.titles.contains(string($0, kAXTitleAttribute))
      }) {
        let result = press(entry)
        if item == .quit && result == .cannotComplete && running.isTerminated { return }
        guard result == .success else {
          throw UIError("AXPress \(item.rawValue): \(result.rawValue)")
        }
        return
      }
      Thread.sleep(forTimeInterval: 0.08)
    }
    for menu in menus { AXUIElementPerformAction(menu, kAXCancelAction as CFString) }
    throw UIError("Menu item \(item.rawValue) unavailable after AXPress (\(opening.rawValue))")
  }

  func editor() throws -> AXUIElement {
    let editors = windows.filter { string($0, kAXSubroleAttribute) == kAXSystemDialogSubrole }
      .flatMap { textAreas($0, depth: 12) }
    guard editors.count == 1, let editor = editors.first else {
      throw UIError("Expected one input-panel editor, found \(editors.count)")
    }
    return editor
  }

  func send(_ key: Key, text: String?) throws {
    guard CGPreflightPostEventAccess() else { throw UIError("CGPreflightPostEventAccess=false") }
    if key == .rightShift {
      try checkHotkeys(verificationBundleID: bundleID)
      let (status, value) = read(root, kAXWindowsAttribute)
      guard status == .success, (value as? [AXUIElement])?.isEmpty == true else {
        throw UIError("Right Shift is only sent to a windowless verification app")
      }
      try post(60, flags: CGEventFlags(rawValue: CGEventFlags.maskShift.rawValue | 0x4),
               modifierTap: true)
      return
    }

    _ = try editor()
    switch key {
    case .rightShift: break
    case .text:
      for character in text ?? "" { try post(0, unicode: Array(String(character).utf16)) }
    case .confirm: try post(36, flags: .maskCommand)
    case .escape: try post(53)
    }
  }

  private func post(
    _ code: CGKeyCode, flags: CGEventFlags = [], unicode: [UniChar] = [],
    modifierTap: Bool = false
  ) throws {
    let source = CGEventSource(stateID: .combinedSessionState)
    for down in [true, false] {
      guard !running.isTerminated,
        let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
      else { throw UIError("Could not create event for the verification PID") }
      event.timestamp = DispatchTime.now().uptimeNanoseconds
      if modifierTap { event.type = .flagsChanged }
      event.flags = modifierTap && !down ? [] : flags
      if !unicode.isEmpty {
        event.keyboardSetUnicodeString(stringLength: unicode.count, unicodeString: unicode)
      }
      event.postToPid(running.processIdentifier)
      if modifierTap && down { Thread.sleep(forTimeInterval: 0.08) }
    }
  }
}

@MainActor
private func checkHotkeys(verificationBundleID: String) throws {
  let installedBundleID = "com.ryotapoi.Koecho"
  let installedRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: installedBundleID).isEmpty
  print("Installed app running: \(installedRunning)")
  let verification = try hotkey(verificationBundleID, requireSaved: true)
  let normal = try hotkey(installedBundleID, requireSaved: installedRunning)
  print("Verification: \(verification.modifierKey.rawValue) \(verification.side.rawValue) \(verification.tapMode.rawValue)")
  print("Installed: \(normal.modifierKey.rawValue) \(normal.side.rawValue) \(normal.tapMode.rawValue)")
  let sameKey = verification.modifierKey == normal.modifierKey
    && (verification.side == normal.side || normal.modifierKey == .fn)
  let conflicts = installedRunning && sameKey
  print("Hotkey conflict: \(conflicts)")
  guard !conflicts else { throw UIError("Verification hotkey conflicts with the running installed app") }
  guard verification.modifierKey == .shift, verification.side == .right,
    verification.tapMode == .singleToggle
  else { throw UIError("Expected a single right Shift tap for verification") }
}

private func hotkey(_ domain: String, requireSaved: Bool) throws -> HotkeyConfig {
  guard let saved = UserDefaults.standard.persistentDomain(forName: domain)?["hotkeyConfig"] else {
    if requireSaved { throw UIError("Missing hotkey settings for \(domain)") }
    return .default
  }
  guard let data = saved as? Data else { throw UIError("Invalid hotkey settings for \(domain)") }
  return try JSONDecoder().decode(HotkeyConfig.self, from: data)
}

private func read(_ node: AXUIElement, _ attribute: String) -> (AXError, CFTypeRef?) {
  var value: CFTypeRef?
  let result = AXUIElementCopyAttributeValue(node, attribute as CFString, &value)
  return (result, value)
}

private func element(_ value: CFTypeRef?) -> AXUIElement? {
  guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
  return (value as! AXUIElement)
}

private func string(_ node: AXUIElement, _ attribute: String) -> String {
  read(node, attribute).1 as? String ?? ""
}

private func children(_ node: AXUIElement, attribute: String = kAXChildrenAttribute) -> [AXUIElement] {
  read(node, attribute).1 as? [AXUIElement] ?? []
}

private func textAreas(_ node: AXUIElement, depth: Int) -> [AXUIElement] {
  if string(node, kAXRoleAttribute) == kAXTextAreaRole { return [node] }
  guard depth > 0 else { return [] }
  return children(node).flatMap { textAreas($0, depth: depth - 1) }
}

private func press(_ node: AXUIElement) -> AXError {
  AXUIElementPerformAction(node, kAXPressAction as CFString)
}

@MainActor
private func withClipboard(_ value: String) throws {
  let board = NSPasteboard.general
  let saved = (board.pasteboardItems ?? []).compactMap { original -> NSPasteboardItem? in
    let item = NSPasteboardItem()
    for type in original.types {
      if let data = original.data(forType: type) { item.setData(data, forType: type) }
    }
    return item.types.isEmpty ? nil : item
  }
  board.clearContents()
  let seeded = board.setString(value, forType: .string)
  if seeded {
    print("Clipboard fixture ready")
    fflush(stdout)
    _ = readLine()
  }
  board.clearContents()
  guard saved.isEmpty || board.writeObjects(saved) else { throw UIError("Clipboard restore failed") }
  guard seeded else { throw UIError("Clipboard fixture write failed") }
  print("Clipboard restored")
}

@main
struct VerificationUI {
  @MainActor static func main() {
    do {
      try run(Array(CommandLine.arguments.dropFirst()))
    } catch {
      FileHandle.standardError.write(Data("\(error)\n".utf8))
      exit(1)
    }
  }

  @MainActor private static func run(_ args: [String]) throws {
    if args.count == 2 && args[0] == "hotkeys" {
      try checkHotkeys(verificationBundleID: args[1])
      return
    }
    if args.count == 2 && args[0] == "clipboard" {
      try withClipboard(args[1])
      return
    }
    if args.count == 2 && args[0] == "clipboard-equals" {
      guard NSPasteboard.general.string(forType: .string) == args[1] else {
        throw UIError("Clipboard does not match the fixture value")
      }
      print("Clipboard matches the fixture value")
      return
    }

    guard args.count >= 4, let pid = pid_t(args[0]) else { throw UIError("Missing verification target") }
    let app = try VerificationApp(pid: pid, path: args[1], bundleID: args[2])
    switch args[3] {
    case "state": try app.state()
    case "body":
      let (status, value) = read(try app.editor(), kAXValueAttribute)
      guard status == .success, let body = value as? String else { throw UIError("AXValue: \(status.rawValue)") }
      print(body)
    case "menu":
      guard args.count == 5, let item = MenuItem(rawValue: args[4]) else { throw UIError("Missing menu item") }
      try app.menu(item)
    case "key":
      guard args.count >= 5, let key = Key(rawValue: args[4]) else { throw UIError("Missing key") }
      try app.send(key, text: args.count == 6 ? args[5] : nil)
    default: throw UIError("Unknown verification operation")
    }
  }
}
