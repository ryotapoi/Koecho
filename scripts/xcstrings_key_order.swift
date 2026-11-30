import Foundation

// Xcode writes string catalog keys in localizedStandardCompare order.
let input = FileHandle.standardInput.readDataToEndOfFile()
let keys = try JSONDecoder().decode([String].self, from: input)
let sorted = keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
FileHandle.standardOutput.write(try JSONEncoder().encode(sorted))
