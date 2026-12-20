import Foundation

@main
struct ScriptInterfaceProbe {
  private enum ProbeError: Error {
    case environmentNotSet
  }

  static func main() throws {
    let runner = ScriptRunner()
    let context = ScriptRunnerContext(
      selection: "b", selectionStart: "3", selectionEnd: "4", prompt: "sample prompt")
    let parent = [
      "PATH": "/usr/bin:/bin",
      "HOME": "/koecho-test/home",
      "__CF_TEST_SENTINEL": "private",
      "KOECHO_TEST_UNRELATED": "unrelated",
      "KOECHO_SELECTION": "parent selection",
    ]
    var changedParent = parent
    changedParent["PATH"] = "/bin:/usr/bin"
    changedParent["HOME"] = "/koecho-test/another-home"
    let scenarios = [
      "provided": (context, parent),
      "changed parent": (context, changedParent),
      "empty parent": (ScriptRunnerContext(), [:]),
    ]
    let environments = try scenarios.mapValues { (context, parentEnvironment) in
      let process = runner.makeProcess(
        command: ShellCommand(configuredText: "example"), context: context, parentEnvironment: parentEnvironment)
      guard let environment = process.environment else {
        throw ProbeError.environmentNotSet
      }
      return environment
    }
    try FileHandle.standardOutput.write(contentsOf: JSONEncoder().encode(environments))
  }
}
