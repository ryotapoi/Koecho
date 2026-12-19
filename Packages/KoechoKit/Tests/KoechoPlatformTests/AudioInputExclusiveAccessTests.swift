import KoechoCore
import Testing

@testable import KoechoPlatform

@MainActor
struct AudioInputExclusiveAccessTests {
  @Test func acquireAndReleaseUpdateUsage() {
    let access = AudioInputExclusiveAccess()

    #expect(access.isInUse == false)
    let id = access.acquire()
    #expect(access.isInUse == true)
    access.release(id)
    #expect(access.isInUse == false)
  }

  @Test func acquireCallsOnAcquireHandler() {
    let access = AudioInputExclusiveAccess()
    var called = false
    var monitorOwner = AsyncOperationOwner()
    access.markAsActive(id: monitorOwner.begin()) {
      called = true
    }
    #expect(access.isInUse == true)

    access.acquire()
    #expect(called == true)
  }

  @Test func clearActiveResetsState() {
    let access = AudioInputExclusiveAccess()
    var called = false
    var idOwner = AsyncOperationOwner()
    let id = idOwner.begin()
    access.markAsActive(id: id) { called = true }
    #expect(access.isInUse == true)

    access.clearActive(id)
    #expect(access.isInUse == false)
    access.acquire()
    #expect(!called)
  }

  @Test func staleMonitorCleanupDoesNotReleaseRecognitionOrNewMonitor() {
    let access = AudioInputExclusiveAccess()
    var oldIDOwner = AsyncOperationOwner()
    let oldID = oldIDOwner.begin()
    access.markAsActive(id: oldID) {}
    let recognitionID = access.acquire()
    access.clearActive(oldID)
    #expect(access.isInUse)
    access.release(recognitionID)
    var newIDOwner = AsyncOperationOwner()
    let newID = newIDOwner.begin()
    access.markAsActive(id: newID) {}
    access.clearActive(oldID)
    #expect(access.isInUse)
    access.clearActive(newID)
    #expect(!access.isInUse)
  }

  @Test func staleCancellationCannotRemoveNewMonitoringRequest() {
    let access = AudioInputExclusiveAccess()
    let recognition = access.acquire()
    var resumed: [String] = []
    let old = access.resumeMonitoringOnRelease { resumed.append("A") }
    let current = access.resumeMonitoringOnRelease { resumed.append("B") }

    access.cancelMonitoringResume(old)
    access.release(recognition)
    #expect(resumed == ["B"])

    access.cancelMonitoringResume(current)
    access.release(access.acquire())
    #expect(resumed == ["B"])
  }

  @Test func separateInstancesDoNotShareExclusiveAccessState() {
    let first = AudioInputExclusiveAccess()
    let second = AudioInputExclusiveAccess()

    first.acquire()

    #expect(first.isInUse)
    #expect(!second.isInUse)
  }
}
