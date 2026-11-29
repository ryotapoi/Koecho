import Testing

@testable import Koecho

@MainActor
struct AppStartupAccessibilityTests {
  @Test(arguments: [(nil as String?, 1), ("1", 0), ("0", 1)])
  func launchRequestsAccessibilityUnlessRunningInPreviews(
    previewEnvironmentValue: String?, expectedRequests: Int
  ) {
    var requests = 0
    _ = KoechoApp(isTesting: false, previewEnvironmentValue: previewEnvironmentValue) {
      requests += 1
      return false
    }
    #expect(requests == expectedRequests)
  }

  @Test func hostedLaunchSkipsAccessibilityRequest() {
    #expect(KoechoApp.isTesting)
    var requests = 0
    _ = KoechoApp(previewEnvironmentValue: nil) {
      requests += 1
      return false
    }
    #expect(requests == 0)
  }
}
