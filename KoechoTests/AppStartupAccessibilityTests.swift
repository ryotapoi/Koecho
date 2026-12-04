import Testing

@testable import Koecho

@MainActor
struct AppStartupAccessibilityTests {
  @Test(arguments: [(nil as String?, false, 1), ("1", false, 0), ("0", false, 1), (nil, true, 0)])
  func launchRequestsAccessibilityUnlessRunningInPreviewsOrHistoryUITests(
    previewEnvironmentValue: String?, isHistoryUITest: Bool, expectedRequests: Int
  ) {
    var requests = 0
    _ = KoechoApp(
      isTesting: false, previewEnvironmentValue: previewEnvironmentValue,
      isHistoryUITest: isHistoryUITest
    ) {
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
