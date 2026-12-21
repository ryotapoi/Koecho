import AppKit
import KoechoCore
import os

@MainActor
public protocol Pasting {
  func paste(
    text: String, to application: NSRunningApplication,
    pasteDelay: TimeInterval
  ) async throws
  func restoreClipboard()
}

public nonisolated enum ClipboardPasterError: Error, Equatable {
  case accessibilityNotTrusted
  case failedToCreateCGEvent
  case targetAppTerminated
  case targetAppNotFrontmost
  case failedToWriteClipboard
}

public nonisolated struct PasteboardItem: Sendable {
  public let types: [NSPasteboard.PasteboardType]
  public let dataByType: [NSPasteboard.PasteboardType: Data]

  public init(types: [NSPasteboard.PasteboardType], dataByType: [NSPasteboard.PasteboardType: Data])
  {
    self.types = types
    self.dataByType = dataByType
  }
}

@MainActor
protocol ClipboardPasteTarget {
  var isTerminated: Bool { get }
  var isFrontmost: Bool { get }
  var localizedName: String? { get }

  func activate()
}

private struct RunningApplicationPasteTarget: ClipboardPasteTarget {
  let application: NSRunningApplication

  var isTerminated: Bool { application.isTerminated }
  var isFrontmost: Bool { NSWorkspace.shared.frontmostApplication == application }
  var localizedName: String? { application.localizedName }

  func activate() {
    application.activate()
  }
}

@MainActor
public func savePasteboard(_ pasteboard: NSPasteboard) -> [PasteboardItem] {
  guard let items = pasteboard.pasteboardItems else { return [] }
  return items.map { item in
    let types = item.types
    var dataByType: [NSPasteboard.PasteboardType: Data] = [:]
    for type in types {
      if let data = item.data(forType: type) {
        dataByType[type] = data
      }
    }
    return PasteboardItem(types: types, dataByType: dataByType)
  }
}

@MainActor
public func restorePasteboard(_ pasteboard: NSPasteboard, from items: [PasteboardItem]) -> Bool {
  pasteboard.clearContents()
  let pbItems = items.map { item in
    let pbItem = NSPasteboardItem()
    for type in item.types {
      if let data = item.dataByType[type] {
        pbItem.setData(data, forType: type)
      }
    }
    return pbItem
  }
  return pbItems.isEmpty || pasteboard.writeObjects(pbItems)
}

@MainActor
protocol ClipboardPasteboard {
  var name: NSPasteboard.Name { get }
  var changeCount: Int { get }

  func snapshot() -> [PasteboardItem]
  func clearContents() -> Int
  func writeText(_ text: String) -> Bool
  func restore(_ contents: [PasteboardItem]) -> Bool
}

extension NSPasteboard: ClipboardPasteboard {
  func snapshot() -> [PasteboardItem] { savePasteboard(self) }
  func writeText(_ text: String) -> Bool { setString(text, forType: .string) }
  func restore(_ contents: [PasteboardItem]) -> Bool { restorePasteboard(self, from: contents) }
}

@MainActor
public final class ClipboardPaster: Pasting {
  @MainActor
  private final class PendingClipboardRestore {
    let pasteboard: any ClipboardPasteboard
    let contents: [PasteboardItem]
    private let ownedChangeCount: Int

    var ownsPasteboard: Bool { pasteboard.changeCount == ownedChangeCount }

    init(clearing pasteboard: any ClipboardPasteboard, preserving contents: [PasteboardItem]) {
      self.pasteboard = pasteboard
      self.contents = contents
      ownedChangeCount = pasteboard.clearContents()
    }
  }

  private let logger = Logger(subsystem: Logger.koechoSubsystem, category: "ClipboardPaster")
  private let cgEventClient: any CGEventClient
  private let readPasteboard: @MainActor () -> any ClipboardPasteboard
  private let makeTarget: @MainActor (NSRunningApplication) -> any ClipboardPasteTarget
  private var restoreTask: Task<Void, Never>?
  private var pendingRestore: PendingClipboardRestore?

  public var hasPendingRestore: Bool { pendingRestore != nil }

  public nonisolated convenience init(
    cgEventClient: any CGEventClient = LiveCGEventClient()
  ) {
    self.init(cgEventClient: cgEventClient, readPasteboard: { NSPasteboard.general })
  }

  nonisolated init(
    cgEventClient: any CGEventClient,
    readPasteboard: @escaping @MainActor () -> any ClipboardPasteboard,
    makeTarget: @escaping @MainActor (NSRunningApplication) -> any ClipboardPasteTarget = {
      RunningApplicationPasteTarget(application: $0)
    }
  ) {
    self.cgEventClient = cgEventClient
    self.readPasteboard = readPasteboard
    self.makeTarget = makeTarget
  }

  public func paste(
    text: String,
    to application: NSRunningApplication,
    pasteDelay: TimeInterval
  ) async throws {
    try await paste(
      text: text,
      to: makeTarget(application),
      using: readPasteboard(), pasteDelay: pasteDelay)
  }

  func paste(
    text: String,
    to target: some ClipboardPasteTarget,
    using pasteboard: any ClipboardPasteboard,
    pasteDelay: TimeInterval,
    waitAfterActivation: @MainActor () async throws -> Void = {
      try await Task.sleep(for: .milliseconds(100))
    }
  ) async throws {
    guard cgEventClient.isProcessTrusted() else {
      logger.error("Accessibility not trusted")
      throw ClipboardPasterError.accessibilityNotTrusted
    }

    guard !target.isTerminated else {
      logger.error("Target application is terminated")
      throw ClipboardPasterError.targetAppTerminated
    }

    if let pendingRestore, pendingRestore.pasteboard.name != pasteboard.name {
      restoreClipboard()
    } else {
      restoreTask?.cancel()
      restoreTask = nil
    }

    let contents: [PasteboardItem]
    if let pendingRestore, pendingRestore.ownsPasteboard {
      contents = pendingRestore.contents
    } else {
      contents = pasteboard.snapshot()
      logger.debug("Saved clipboard contents (\(contents.count) items)")
    }
    let restore = PendingClipboardRestore(clearing: pasteboard, preserving: contents)
    pendingRestore = restore

    guard pasteboard.writeText(text) else {
      logger.error("Failed to write paste text to clipboard")
      throw ClipboardPasterError.failedToWriteClipboard
    }

    target.activate()
    logger.debug(
      "Requested activation of target app: \(target.localizedName ?? "unknown", privacy: .public)")

    try await waitAfterActivation()

    guard pendingRestore === restore else { throw CancellationError() }
    guard !target.isTerminated else {
      logger.error("Target application terminated while waiting to paste")
      throw ClipboardPasterError.targetAppTerminated
    }
    guard target.isFrontmost else {
      logger.error("Target application is not frontmost")
      throw ClipboardPasterError.targetAppNotFrontmost
    }
    try cgEventClient.simulatePaste()

    let delay = pasteDelay
    restoreTask = Task { [weak self] in
      try? await Task.sleep(for: .seconds(delay))
      guard !Task.isCancelled, let self else { return }
      self.restoreClipboard()
    }
  }

  public func finishPendingRestore() async {
    while let restoreTask {
      await restoreTask.value
    }
    restoreClipboard()
  }

  public func restoreClipboard() {
    restoreTask?.cancel()
    restoreTask = nil

    guard let pendingRestore else { return }
    if pendingRestore.ownsPasteboard {
      if pendingRestore.pasteboard.restore(pendingRestore.contents) {
        logger.debug("Clipboard restored")
      } else {
        logger.error("Failed to restore clipboard")
      }
    }
    self.pendingRestore = nil
  }
}
