@preconcurrency import Foundation

struct Transfer: @unchecked Sendable {}
struct QualifiedTransfer: @unchecked Swift /* module */ . Sendable {}
nonisolated(unsafe) var shared = 0
@preconcurrency @MainActor func update() {}
nonisolated(unsafe) let callback = {}
nonisolated func inspect() {}

let documentation = "@preconcurrency nonisolated(unsafe) @unchecked Sendable"
// @preconcurrency nonisolated(unsafe) @unchecked Sendable
