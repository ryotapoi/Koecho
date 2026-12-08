import AppKit
import ApplicationServices

private struct UIError: Error, CustomStringConvertible {
  let description: String
  init(_ description: String) { self.description = description }
}

private enum MenuItem: String {
  case list, settings, panel

  var titles: [String] {
    switch self {
    case .list: []
    case .settings: ["Settings...", "Settings…", "設定...", "設定…"]
    case .panel: ["Open Input Panel", "入力パネルを開く"]
    }
  }
}

@MainActor
private struct VerificationApp {
  let root: AXUIElement

  init(pid: pid_t, path: String, bundleID: String) throws {
    let matches = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
    guard let running = matches.first, matches.count == 1, running.processIdentifier == pid,
      running.bundleURL?.resolvingSymlinksInPath().path
        == URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    else { throw UIError("Expected exactly one running verification app at the owned PID and path") }
    guard AXIsProcessTrusted() else { throw UIError("AXIsProcessTrusted=false") }
    root = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(root, 1)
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

private func press(_ node: AXUIElement) -> AXError {
  AXUIElementPerformAction(node, kAXPressAction as CFString)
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
    guard args.count >= 4, let pid = pid_t(args[0]) else { throw UIError("Missing verification target") }
    let app = try VerificationApp(pid: pid, path: args[1], bundleID: args[2])
    switch args[3] {
    case "state": try app.state()
    case "menu":
      guard args.count == 5, let item = MenuItem(rawValue: args[4]) else { throw UIError("Missing menu item") }
      try app.menu(item)
    default: throw UIError("Unknown verification operation")
    }
  }
}
