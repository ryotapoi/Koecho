import Foundation
import KoechoTestSupport
import Testing

struct TemporaryDefaultsSuiteTests {
  @Test func readsUpdatedValueAfterOpeningWithInitialValues() {
    let suite = TemporaryDefaultsSuite()
    let key = "sample-value"
    let defaults = suite.open(containing: [key: "initial"])
    #expect(defaults.string(forKey: key) == "initial")

    defaults.set("updated", forKey: key)

    #expect(defaults.string(forKey: key) == "updated")
    #expect(suite.open().string(forKey: key) == "updated")
  }
}
