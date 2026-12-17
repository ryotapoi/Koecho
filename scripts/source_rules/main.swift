import Foundation

let rules = [productionSettingsRule]
guard CommandLine.arguments.count >= 2 else {
  FileHandle.standardError.write(
    Data("usage: source-rules <repository-root> [external-rule ...]\n".utf8))
  exit(2)
}
let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let externalFixtureRules = Set(CommandLine.arguments.dropFirst(2))

do {
  let problems = try checkSourceRules(rules, root: root, externalFixtureRules: externalFixtureRules)
  if !problems.isEmpty {
    FileHandle.standardError.write(Data((problems.joined(separator: "\n") + "\n").utf8))
    exit(1)
  }
  print("Source rules passed (\(rules.count) registered).")
} catch {
  FileHandle.standardError.write(Data("source-rules: \(error)\n".utf8))
  exit(1)
}
