public struct ShellCommand: Equatable, Sendable {
  let text: String

  init(configuredText: String) {
    text = configuredText
  }
}
