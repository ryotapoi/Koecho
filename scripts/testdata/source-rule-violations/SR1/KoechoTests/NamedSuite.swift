import Foundation

let suite = "test-\(UUID().uuidString)"
let defaults = UserDefaults(suiteName: suite)!
let qualified = Foundation.UserDefaults(suiteName: suite)
let explicit = UserDefaults.init(suiteName: suite)
let implicit: UserDefaults? = .init(suiteName: suite)
let isolated = TemporaryDefaultsSuite().open()
