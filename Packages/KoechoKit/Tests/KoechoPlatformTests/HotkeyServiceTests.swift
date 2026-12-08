import AppKit
import Carbon.HIToolbox
import Foundation
import KoechoCore
import Testing

@testable import KoechoPlatform

@MainActor
struct HotkeyServiceTests {
  let fnKeyCode = UInt16(kVK_Function)

  private func makeService(
    tapMode: TapMode = .singleToggle,
    isPanelVisible: @escaping @MainActor () -> Bool = { false },
    onSingleTap: @escaping @MainActor () -> Void = {},
    onDoubleTap: @escaping @MainActor () -> Void = {},
    monitors: TestMonitors? = nil,
    clock: ExpiryClock? = nil
  ) -> HotkeyService {
    let config = HotkeyConfig(modifierKey: .fn, side: .left, tapMode: tapMode)
    if let clock {
      return HotkeyService(
        hotkeyConfig: config, isPanelVisible: isPanelVisible,
        onSingleTap: onSingleTap, onDoubleTap: onDoubleTap,
        eventMonitors: monitors?.registration ?? .live,
        scheduleExpiry: clock.schedule
      )
    }
    return HotkeyService(
      hotkeyConfig: config,
      isPanelVisible: isPanelVisible,
      onSingleTap: onSingleTap,
      onDoubleTap: onDoubleTap
    )
  }

  @Test func singleToggleModeImmediateSingleTap() {
    var singleTapCount = 0
    let service = makeService(tapMode: .singleToggle, onSingleTap: { singleTapCount += 1 })
    defer { service.stop() }
    service.processEvent(type: .flagsChanged, keyCode: fnKeyCode, flags: .function, timestamp: 1.0)
    #expect(singleTapCount == 0)
    service.processEvent(type: .flagsChanged, keyCode: fnKeyCode, flags: [], timestamp: 1.1)
    #expect(singleTapCount == 1)
  }

  @Test func singleToggleModeNoDoubleTapCallback() {
    var doubleTapCount = 0
    let service = makeService(tapMode: .singleToggle, onDoubleTap: { doubleTapCount += 1 })
    defer { service.stop() }
    service.processEvent(type: .flagsChanged, keyCode: fnKeyCode, flags: .function, timestamp: 1.0)
    service.processEvent(type: .flagsChanged, keyCode: fnKeyCode, flags: [], timestamp: 1.1)
    service.processEvent(type: .flagsChanged, keyCode: fnKeyCode, flags: .function, timestamp: 1.2)
    service.processEvent(type: .flagsChanged, keyCode: fnKeyCode, flags: [], timestamp: 1.25)
    #expect(doubleTapCount == 0)
  }

  @Test func doubleTapModeDoubleTapCallsOnDoubleTap() {
    var doubleTapCount = 0
    let service = makeService(tapMode: .doubleTapToShow, onDoubleTap: { doubleTapCount += 1 })
    defer { service.stop() }
    service.processEvent(type: .flagsChanged, keyCode: fnKeyCode, flags: .function, timestamp: 1.0)
    service.processEvent(type: .flagsChanged, keyCode: fnKeyCode, flags: [], timestamp: 1.1)
    #expect(doubleTapCount == 0)
    service.processEvent(type: .flagsChanged, keyCode: fnKeyCode, flags: .function, timestamp: 1.2)
    service.processEvent(type: .flagsChanged, keyCode: fnKeyCode, flags: [], timestamp: 1.25)
    #expect(doubleTapCount == 1)
  }

  @Test func doubleTapModePanelVisibleSingleTapImmediate() {
    var singleTapCount = 0
    let service = makeService(
      tapMode: .doubleTapToShow, isPanelVisible: { true }, onSingleTap: { singleTapCount += 1 })
    defer { service.stop() }
    service.processEvent(type: .flagsChanged, keyCode: fnKeyCode, flags: .function, timestamp: 1.0)
    service.processEvent(type: .flagsChanged, keyCode: fnKeyCode, flags: [], timestamp: 1.1)
    #expect(singleTapCount == 1)
  }

  @Test func doubleTapModeExpiryCallsSingleTap() {
    var singleTapCount = 0
    let service = makeService(tapMode: .doubleTapToShow, onSingleTap: { singleTapCount += 1 })
    defer { service.stop() }
    service.processEvent(type: .flagsChanged, keyCode: fnKeyCode, flags: .function, timestamp: 1.0)
    service.processEvent(type: .flagsChanged, keyCode: fnKeyCode, flags: [], timestamp: 1.1)
    #expect(singleTapCount == 0)
    service.expireDoubleTapWindow()
    #expect(singleTapCount == 1)
  }

  @Test(arguments: [false, true])
  func interruptedTapStartsNewTimer(completeDoubleTap: Bool) async throws {
    var singleTapCount = 0
    var doubleTapCount = 0
    let service = makeService(
      tapMode: .doubleTapToShow,
      onSingleTap: { singleTapCount += 1 }, onDoubleTap: { doubleTapCount += 1 })
    defer { service.stop() }
    let clock = ContinuousClock()
    let start = clock.now
    service.processEvent(type: .flagsChanged, keyCode: fnKeyCode, flags: .function, timestamp: 0.95)
    service.processEvent(type: .flagsChanged, keyCode: fnKeyCode, flags: [], timestamp: 1.0)
    try await clock.sleep(until: start + .milliseconds(50))
    service.processEvent(
      type: .flagsChanged, keyCode: UInt16(kVK_Shift), flags: .shift, timestamp: 1.05)
    try await clock.sleep(until: start + .milliseconds(100))
    service.processEvent(
      type: .flagsChanged, keyCode: UInt16(kVK_Shift), flags: [], timestamp: 1.1)
    try await clock.sleep(until: start + .milliseconds(150))
    service.processEvent(type: .flagsChanged, keyCode: fnKeyCode, flags: .function, timestamp: 1.15)
    try await clock.sleep(until: start + .milliseconds(200))
    service.processEvent(type: .flagsChanged, keyCode: fnKeyCode, flags: [], timestamp: 1.2)
    try await clock.sleep(until: start + .milliseconds(350))
    // The interrupted timer's 300 ms deadline must not expire the new tap.
    #expect(singleTapCount == 0)
    #expect(service.detector.state == .waitingForSecondTap(firstTapTime: 1.2))
    if completeDoubleTap {
      service.processEvent(
        type: .flagsChanged, keyCode: fnKeyCode, flags: .function, timestamp: 1.35)
      try await clock.sleep(until: start + .milliseconds(400))
      service.processEvent(type: .flagsChanged, keyCode: fnKeyCode, flags: [], timestamp: 1.4)
      #expect(doubleTapCount == 1)
    }
    try await clock.sleep(until: start + .milliseconds(650))
    #expect(singleTapCount == (completeDoubleTap ? 0 : 1))
    #expect(doubleTapCount == (completeDoubleTap ? 1 : 0))
  }

  @Test func duplicateReleaseDoesNotExtendTimer() async throws {
    var singleTapCount = 0
    let service = makeService(tapMode: .doubleTapToShow, onSingleTap: { singleTapCount += 1 })
    defer { service.stop() }
    let clock = ContinuousClock()
    let start = clock.now
    service.processEvent(type: .flagsChanged, keyCode: fnKeyCode, flags: .function, timestamp: 1.0)
    service.processEvent(type: .flagsChanged, keyCode: fnKeyCode, flags: [], timestamp: 1.1)
    try await clock.sleep(until: start + .milliseconds(200))
    service.processEvent(type: .flagsChanged, keyCode: fnKeyCode, flags: [], timestamp: 1.1)
    try await clock.sleep(until: start + .milliseconds(400))
    #expect(singleTapCount == 1)
    #expect(service.detector.state == .idle)
  }

  @Test(arguments: [false, true])
  func lateSecondTapStartsFreshWait(completeDoubleTap: Bool) {
    var singleTapCount = 0
    var doubleTapCount = 0
    let clock = ExpiryClock()
    let service = makeService(
      tapMode: .doubleTapToShow,
      onSingleTap: { singleTapCount += 1 }, onDoubleTap: { doubleTapCount += 1 }, clock: clock)
    defer { service.stop() }

    service.processEvent(type: .flagsChanged, keyCode: fnKeyCode, flags: .function, timestamp: 0.95)
    service.processEvent(type: .flagsChanged, keyCode: fnKeyCode, flags: [], timestamp: 1.0)
    clock.advance(by: 0.1)
    service.processEvent(type: .flagsChanged, keyCode: fnKeyCode, flags: .function, timestamp: 1.31)
    service.processEvent(type: .flagsChanged, keyCode: fnKeyCode, flags: [], timestamp: 1.36)
    clock.advance(by: 0.15)
    service.processEvent(type: .flagsChanged, keyCode: fnKeyCode, flags: [], timestamp: 1.36)
    clock.advance(by: 0.06, deliveringCancelled: true)
    #expect(singleTapCount == 0)

    if completeDoubleTap {
      service.processEvent(
        type: .flagsChanged, keyCode: fnKeyCode, flags: .function, timestamp: 1.59)
      service.processEvent(type: .flagsChanged, keyCode: fnKeyCode, flags: [], timestamp: 1.64)
    }
    clock.advance(by: 0.1, deliveringCancelled: true)
    #expect(singleTapCount == (completeDoubleTap ? 0 : 1))
    #expect(doubleTapCount == (completeDoubleTap ? 1 : 0))
  }

  @Test(arguments: [false, true])
  func stopDiscardsQueuedNotifications(restartBeforeDelivery: Bool) async throws {
    var singleTapCount = 0
    let monitors = TestMonitors()
    let service = makeService(
      onSingleTap: { singleTapCount += 1 }, monitors: monitors, clock: ExpiryClock())
    defer { service.stop() }
    service.start()

    let press = try modifierEvent(pressed: true, at: 1.0)
    let release = try modifierEvent(pressed: false, at: 1.05)
    let oldGlobal = try #require(monitors.global)
    let oldLocal = try #require(monitors.local)
    oldGlobal(press)
    #expect(oldLocal(release) === release)
    service.stop()
    if restartBeforeDelivery { service.start() }
    await drainEvents()
    #expect(singleTapCount == 0)

    if !restartBeforeDelivery { service.start() }
    oldGlobal(press)
    #expect(oldLocal(release) === release)
    await drainEvents()
    #expect(singleTapCount == 0)

    monitors.global?(try modifierEvent(pressed: true, at: 1.1))
    _ = monitors.local?(try modifierEvent(pressed: false, at: 1.15))
    await drainEvents()
    #expect(singleTapCount == 1)
  }

  @Test func stopDiscardsPartialTapAndOldDeadline() async throws {
    var singleTapCount = 0
    var doubleTapCount = 0
    let monitors = TestMonitors()
    let clock = ExpiryClock()
    let service = makeService(
      tapMode: .doubleTapToShow, onSingleTap: { singleTapCount += 1 },
      onDoubleTap: { doubleTapCount += 1 }, monitors: monitors, clock: clock)
    defer { service.stop() }
    service.start()
    monitors.global?(try modifierEvent(pressed: true, at: 1.0))
    monitors.global?(try modifierEvent(pressed: false, at: 1.05))
    await drainEvents()
    clock.advance(by: 0.1)

    service.stop()
    service.start()
    monitors.global?(try modifierEvent(pressed: true, at: 1.15))
    monitors.global?(try modifierEvent(pressed: false, at: 1.2))
    await drainEvents()
    clock.advance(by: 0.21, deliveringCancelled: true)
    #expect(singleTapCount == 0)
    #expect(doubleTapCount == 0)

    monitors.global?(try modifierEvent(pressed: true, at: 1.4))
    monitors.global?(try modifierEvent(pressed: false, at: 1.45))
    await drainEvents()
    #expect(singleTapCount == 0)
    #expect(doubleTapCount == 1)
  }

  @Test func localOnlyMonitoringRegistersOnceUntilStopped() async throws {
    var singleTapCount = 0
    let monitors = TestMonitors(globalAvailable: false)
    let service = makeService(
      onSingleTap: { singleTapCount += 1 }, monitors: monitors, clock: ExpiryClock())
    defer { service.stop() }
    service.start()
    service.start()
    #expect(monitors.localRegistrations == 1)

    service.stop()
    service.start()
    #expect(monitors.localRegistrations == 2)
    _ = monitors.local?(try modifierEvent(pressed: true, at: 1.0))
    _ = monitors.local?(try modifierEvent(pressed: false, at: 1.05))
    await drainEvents()
    #expect(singleTapCount == 1)
  }

  @Test func updateConfigResetsState() {
    var singleTapCount = 0
    let service = makeService(tapMode: .doubleTapToShow, onSingleTap: { singleTapCount += 1 })
    defer { service.stop() }
    service.processEvent(type: .flagsChanged, keyCode: fnKeyCode, flags: .function, timestamp: 1.0)
    service.processEvent(type: .flagsChanged, keyCode: fnKeyCode, flags: [], timestamp: 1.1)
    let newConfig = HotkeyConfig(modifierKey: .fn, side: .left, tapMode: .doubleTapToShow)
    service.updateConfig(newConfig)
    service.expireDoubleTapWindow()
    #expect(singleTapCount == 0)
  }

  @Test func updateConfigChangesTargetKey() {
    var singleTapCount = 0
    let leftCommandKeyCode = UInt16(kVK_Command)
    let service = makeService(tapMode: .singleToggle, onSingleTap: { singleTapCount += 1 })
    defer { service.stop() }
    let newConfig = HotkeyConfig(modifierKey: .command, side: .left, tapMode: .singleToggle)
    service.updateConfig(newConfig)
    service.processEvent(type: .flagsChanged, keyCode: fnKeyCode, flags: .function, timestamp: 1.0)
    service.processEvent(type: .flagsChanged, keyCode: fnKeyCode, flags: [], timestamp: 1.1)
    #expect(singleTapCount == 0)
    service.processEvent(
      type: .flagsChanged, keyCode: leftCommandKeyCode, flags: .command, timestamp: 2.0)
    service.processEvent(
      type: .flagsChanged, keyCode: leftCommandKeyCode, flags: [], timestamp: 2.1)
    #expect(singleTapCount == 1)
  }

  @Test func keyDownPreventsSingleTapOnExplicitExpiry() {
    var singleTapCount = 0
    let service = makeService(tapMode: .doubleTapToShow, onSingleTap: { singleTapCount += 1 })
    defer { service.stop() }
    service.processEvent(type: .flagsChanged, keyCode: fnKeyCode, flags: .function, timestamp: 1.0)
    service.processEvent(type: .flagsChanged, keyCode: fnKeyCode, flags: [], timestamp: 1.1)
    service.processEvent(type: .keyDown, keyCode: 0, flags: [], timestamp: 1.15)
    service.expireDoubleTapWindow()
    #expect(singleTapCount == 0)
  }

  private func modifierEvent(pressed: Bool, at timestamp: TimeInterval) throws -> NSEvent {
    try #require(
      NSEvent.keyEvent(
        with: .flagsChanged, location: .zero, modifierFlags: pressed ? .function : [],
        timestamp: timestamp, windowNumber: 0, context: nil, characters: "",
        charactersIgnoringModifiers: "", isARepeat: false, keyCode: fnKeyCode
      ))
  }

  private func drainEvents() async {
    await withCheckedContinuation { continuation in
      DispatchQueue.main.async { continuation.resume() }
    }
  }
}

@MainActor
private final class ExpiryClock {
  private final class Expiry {
    let deadline: TimeInterval
    let fire: @MainActor () -> Void
    var cancelled = false

    init(deadline: TimeInterval, fire: @escaping @MainActor () -> Void) {
      self.deadline = deadline
      self.fire = fire
    }
  }

  private var now: TimeInterval = 0
  private var pending: [Expiry] = []

  func schedule(after delay: TimeInterval, fire: @escaping @MainActor () -> Void) -> () -> Void {
    let expiry = Expiry(deadline: now + delay, fire: fire)
    pending.append(expiry)
    return { expiry.cancelled = true }
  }

  func advance(by elapsed: TimeInterval, deliveringCancelled: Bool = false) {
    now += elapsed
    let due = pending.filter { $0.deadline <= now }
    pending.removeAll { $0.deadline <= now }
    for expiry in due where !expiry.cancelled || deliveringCancelled {
      expiry.fire()
    }
  }
}

@MainActor
private final class TestMonitors {
  private let globalAvailable: Bool
  private(set) var global: ((NSEvent) -> Void)?
  private(set) var local: ((NSEvent) -> NSEvent?)?
  private(set) var localRegistrations = 0

  init(globalAvailable: Bool = true) {
    self.globalAvailable = globalAvailable
  }

  var registration: HotkeyService.EventMonitors {
    HotkeyService.EventMonitors(
      addGlobal: { _, handler in
        guard self.globalAvailable else { return nil }
        self.global = handler
        return NSEvent.EventType.keyDown
      },
      addLocal: { _, handler in
        self.localRegistrations += 1
        self.local = handler
        return NSEvent.EventType.flagsChanged
      },
      remove: { monitor in
        switch monitor as? NSEvent.EventType {
        case .keyDown: self.global = nil
        case .flagsChanged: self.local = nil
        default: Issue.record("Unexpected event monitor")
        }
      }
    )
  }
}
