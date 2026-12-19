import AppKit
import Foundation
import KoechoCore
import os

@MainActor
public final class HotkeyService {
  @MainActor
  struct EventMonitors {
    let addGlobal: (NSEvent.EventTypeMask, @escaping (NSEvent) -> Void) -> Any?
    let addLocal: (NSEvent.EventTypeMask, @escaping (NSEvent) -> NSEvent?) -> Any?
    let remove: (Any) -> Void

    static let live = EventMonitors(
      addGlobal: NSEvent.addGlobalMonitorForEvents,
      addLocal: NSEvent.addLocalMonitorForEvents,
      remove: NSEvent.removeMonitor
    )
  }

  typealias ScheduleExpiry = (TimeInterval, @escaping @MainActor () -> Void) -> () -> Void

  private struct MonitoringSession {
    let globalMonitor: Any?
    let localMonitor: Any?
  }

  private let logger = Logger(subsystem: Logger.koechoSubsystem, category: "HotkeyService")
  public private(set) var detector: ModifierTapDetector
  private let eventMonitors: EventMonitors
  private let scheduleExpiry: ScheduleExpiry
  private var monitoringSession: MonitoringSession?
  private var monitoringOwner = AsyncOperationOwner()
  private var timerOwner = AsyncOperationOwner()
  private var cancelTimer: (() -> Void)?

  private var config: HotkeyConfig
  private let isPanelVisible: @MainActor () -> Bool
  private let onSingleTap: @MainActor () -> Void
  private let onDoubleTap: @MainActor () -> Void

  public convenience init(
    hotkeyConfig: HotkeyConfig,
    isPanelVisible: @escaping @MainActor () -> Bool,
    onSingleTap: @escaping @MainActor () -> Void,
    onDoubleTap: @escaping @MainActor () -> Void
  ) {
    self.init(
      hotkeyConfig: hotkeyConfig, isPanelVisible: isPanelVisible,
      onSingleTap: onSingleTap, onDoubleTap: onDoubleTap,
      eventMonitors: .live, scheduleExpiry: Self.scheduleOnMainQueue
    )
  }

  init(
    hotkeyConfig: HotkeyConfig,
    isPanelVisible: @escaping @MainActor () -> Bool,
    onSingleTap: @escaping @MainActor () -> Void,
    onDoubleTap: @escaping @MainActor () -> Void,
    eventMonitors: EventMonitors,
    scheduleExpiry: @escaping ScheduleExpiry
  ) {
    self.config = hotkeyConfig
    self.isPanelVisible = isPanelVisible
    self.onSingleTap = onSingleTap
    self.onDoubleTap = onDoubleTap
    self.eventMonitors = eventMonitors
    self.scheduleExpiry = scheduleExpiry
    self.detector = ModifierTapDetector()
    self.detector.targetKeyCode = hotkeyConfig.keyCode
  }

  public func start() {
    guard monitoringOwner.current == nil else { return }

    let sessionID = monitoringOwner.begin()
    let eventMask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown]

    let globalMonitor = eventMonitors.addGlobal(eventMask) { [weak self] event in
      self?.handleEvent(event, sessionID: sessionID)
    }

    if globalMonitor == nil {
      logger.warning(
        "Failed to register global event monitor — Input Monitoring permission may be missing")
    }

    let localMonitor = eventMonitors.addLocal(eventMask) { [weak self] event in
      self?.handleEvent(event, sessionID: sessionID)
      return event
    }

    guard monitoringOwner.owns(sessionID), globalMonitor != nil || localMonitor != nil else {
      monitoringOwner.applyIfCurrent(sessionID) { monitoringOwner.invalidate() }
      if let globalMonitor { eventMonitors.remove(globalMonitor) }
      if let localMonitor { eventMonitors.remove(localMonitor) }
      return
    }
    monitoringSession = MonitoringSession(
      globalMonitor: globalMonitor, localMonitor: localMonitor)
    logger.info("Hotkey monitoring started")
  }

  public func stop() {
    let session = monitoringSession
    monitoringOwner.invalidate()
    monitoringSession = nil
    detector.state = .idle
    cancelDoubleTapTimer()
    if let globalMonitor = session?.globalMonitor {
      eventMonitors.remove(globalMonitor)
    }
    if let localMonitor = session?.localMonitor {
      eventMonitors.remove(localMonitor)
    }
    logger.info("Hotkey monitoring stopped")
  }

  public func updateConfig(_ newConfig: HotkeyConfig) {
    config = newConfig
    detector.targetKeyCode = newConfig.keyCode
    detector.state = .idle
    cancelDoubleTapTimer()
    logger.info(
      "Hotkey config updated: \(newConfig.modifierKey.rawValue) \(newConfig.side.rawValue) \(newConfig.tapMode.rawValue)"
    )
  }

  private nonisolated func handleEvent(_ event: NSEvent, sessionID: AsyncOperationToken) {
    let type = event.type
    let keyCode = event.keyCode
    let flags = event.modifierFlags
    let timestamp = event.timestamp

    DispatchQueue.main.async { [weak self] in
      guard let self, monitoringSession != nil else { return }
      monitoringOwner.applyIfCurrent(sessionID) {
        processEvent(type: type, keyCode: keyCode, flags: flags, timestamp: timestamp)
      }
    }
  }

  public func processEvent(
    type: NSEvent.EventType, keyCode: UInt16,
    flags: NSEvent.ModifierFlags, timestamp: TimeInterval
  ) {
    switch type {
    case .flagsChanged:
      let targetFlagIsSet = flags.contains(config.modifierFlag)
      let tapResult = detector.handleFlagsChanged(
        keyCode: keyCode, targetFlagIsSet: targetFlagIsSet, now: timestamp
      )
      switch detector.state {
      case .waitingForSecondTap:
        guard cancelTimer == nil else { return }
        if config.tapMode == .singleToggle || isPanelVisible() {
          expireDoubleTapWindow()
        } else {
          startDoubleTapTimer()
        }
      case .idle, .waitingForRelease, .waitingForSecondRelease:
        cancelDoubleTapTimer()
      }

      switch tapResult {
      case .singleTap:
        logger.debug("Single tap detected")
        onSingleTap()
      case .doubleTap:
        logger.debug("Double tap detected")
        onDoubleTap()
      case .none:
        break
      }

    case .keyDown:
      detector.handleKeyDown()
      cancelDoubleTapTimer()

    default:
      break
    }
  }

  private func startDoubleTapTimer() {
    let timerID = timerOwner.begin()
    let cancel = scheduleExpiry(detector.doubleTapInterval) { [weak self] in
      guard let self, cancelTimer != nil else { return }
      timerOwner.applyIfCurrent(timerID) { expireDoubleTapWindow() }
    }
    if timerOwner.owns(timerID) {
      cancelTimer = cancel
    } else {
      cancel()
    }
  }

  private static func scheduleOnMainQueue(
    after delay: TimeInterval, _ expire: @escaping @MainActor () -> Void
  ) -> () -> Void {
    let timer = DispatchSource.makeTimerSource(queue: .main)
    timer.schedule(deadline: .now() + delay)
    timer.setEventHandler { expire() }
    timer.resume()
    return { timer.cancel() }
  }

  func expireDoubleTapWindow() {
    cancelDoubleTapTimer()
    let result = detector.expireDoubleTapWindow()
    if result == .singleTap {
      logger.debug("Single tap detected")
      onSingleTap()
    }
  }

  private func cancelDoubleTapTimer() {
    let cancel = cancelTimer
    timerOwner.invalidate()
    cancelTimer = nil
    cancel?()
  }
}
