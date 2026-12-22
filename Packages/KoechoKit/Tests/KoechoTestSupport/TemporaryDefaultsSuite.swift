import Foundation

public struct TemporaryDefaultsSuite: Sendable {
  private static let directory: URL = {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("koecho-test-defaults-\(UUID().uuidString)")
    atexit { try? FileManager.default.removeItem(at: TemporaryDefaultsSuite.directory) }
    return directory
  }()

  private let name: String

  public init() {
    name = Self.directory.appendingPathComponent(UUID().uuidString).path
  }

  public init(path: String) {
    precondition(path.hasPrefix("/"), "A suite without an absolute path is saved in ~/Library/Preferences.")
    name = path
  }

  public func open(containing values: [String: Any] = [:]) -> UserDefaults {
    let defaults = UserDefaults(suiteName: name)!
    for (key, value) in values {
      defaults.set(value, forKey: key)
    }
    return defaults
  }

  public func contents() -> [String: Any] {
    open().persistentDomain(forName: name) ?? [:]
  }
}
