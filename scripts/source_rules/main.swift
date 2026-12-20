import Foundation

let arguments = Array(CommandLine.arguments.dropFirst())
let countComments = arguments.first == "--comment-lines"
let inventorySuppressions = arguments.first == "--suppression-inventory"
let reporting = countComments || inventorySuppressions
let sourceArguments = arguments.dropFirst(reporting ? 1 : 0)
guard let directory = sourceArguments.first, !reporting || sourceArguments.count == 1 else {
  FileHandle.standardError.write(
    Data(
      ("usage: source-rules <repository-root> [external-rule ...]\n"
        + "       source-rules --comment-lines <repository-root>\n"
        + "       source-rules --suppression-inventory <repository-root>\n").utf8))
  exit(2)
}
let root = URL(fileURLWithPath: directory, isDirectory: true)

do {
  if countComments {
    try writeSwiftCommentCounts(root: root)
    exit(0)
  }
  if inventorySuppressions {
    try writeConcurrencySuppressionInventory(root: root)
    exit(0)
  }
  let rules = [
    productionSettingsRule, panelActionsRule, viewBindingRule, localizationRule, asyncOwnershipRule,
    rejectedImplementationRule, audioMeteringRule,
    shortcutRecordingRule, outputVolumeDuckingRule, scriptReorderingRule, modifierTapTimingRule,
    concurrencySuppressionRule, textEditingBoundaryRule,
  ]
  let externalFixtureRules = Set(sourceArguments.dropFirst())
  let problems =
    try checkSourceRules(rules, root: root, externalFixtureRules: externalFixtureRules)
    + checkFormalLinkFixtures() + checkFormalLinks(root: root)
  if !problems.isEmpty {
    FileHandle.standardError.write(Data((problems.joined(separator: "\n") + "\n").utf8))
    exit(1)
  }
  print("Source rules passed (\(rules.count) registered), including the formal links check.")
} catch {
  FileHandle.standardError.write(Data("source-rules: \(error)\n".utf8))
  exit(1)
}
