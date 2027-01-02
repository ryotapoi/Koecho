import Foundation
import HaasCoreML
import Testing

@testable import KoechoPlatform

@MainActor
struct HaasModelInstallationTests {
  @Test func modelFailureShowsItsOwnExplanation() {
    let failure: any Error = HaasError.loadFailed("cannot load encoder (16.0 GB of storage free)")
    #expect(failure.localizedDescription == "cannot load encoder (16.0 GB of storage free)")
  }
}
