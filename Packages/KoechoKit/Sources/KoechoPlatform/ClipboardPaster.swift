import AppKit
import KoechoCore
import os

@MainActor
public protocol Pasting {
  func paste(
    text: String, to application: NSRunningApplication, using pasteboard: NSPasteboard,
    pasteDelay: TimeInterval
  ) async throws
  func restoreClipboard()
}

public nonisolated enum ClipboardPasterError: Error, Equatable {
  case accessibilityNotTrusted
  case failedToCreateCGEvent
  case targetAppTerminated
  case targetAppNotFrontmost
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
public final class ClipboardPaster: Pasting {
  @MainActor
  private struct PendingClipboardRestore {
    let pasteboard: NSPasteboard
    let contents: [PasteboardItem]
    private let ownedChangeCount: Int

    var ownsPasteboard: Bool { pasteboard.changeCount == ownedChangeCount }

    init(writing text: String, to pasteboard: NSPasteboard) {
      self.init(writing: text, to: pasteboard, contents: savePasteboard(pasteboard))
    }

    private init(writing text: String, to pasteboard: NSPasteboard, contents: [PasteboardItem]) {
      self.pasteboard = pasteboard
      self.contents = contents
      pasteboard.clearContents()
      pasteboard.setString(text, forType: .string)
      ownedChangeCount = pasteboard.changeCount
    }

    func replacingPasteText(_ text: String) -> Self {
      Self(writing: text, to: pasteboard, contents: contents)
    }
  }

  private let logger = Logger(subsystem: Logger.koechoSubsystem, category: "ClipboardPaster")
  private let cgEventClient: any CGEventClient
  private var restoreTask: Task<Void, Never>?
  private var pendingRestore: PendingClipboardRestore?

  public nonisolated init(
    cgEventClient: any CGEventClient = LiveCGEventClient()
  ) {
    self.cgEventClient = cgEventClient
  }

  public func paste(
    text: String,
    to application: NSRunningApplication,
    using pasteboard: NSPasteboard = .general,
    pasteDelay: TimeInterval
  ) async throws {
    try await paste(
      text: text,
      to: RunningApplicationPasteTarget(application: application),
      using: pasteboard, pasteDelay: pasteDelay)
  }

  func paste(
    text: String,
    to target: some ClipboardPasteTarget,
    using pasteboard: NSPasteboard = .general,
    pasteDelay: TimeInterval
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

    if let pendingRestore, pendingRestore.ownsPasteboard {
      self.pendingRestore = pendingRestore.replacingPasteText(text)
    } else {
      let restore = PendingClipboardRestore(writing: text, to: pasteboard)
      pendingRestore = restore
      logger.debug("Saved clipboard contents (\(restore.contents.count) items)")
    }

    target.activate()
    logger.debug(
      "Requested activation of target app: \(target.localizedName ?? "unknown", privacy: .public)")

    // CancellationError here is safe: clipboard is set but paste won't fire,
    // and the caller's catch block will call restoreClipboard().
    try await Task.sleep(for: .milliseconds(100))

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

  public func restoreClipboard() {
    restoreTask?.cancel()
    restoreTask = nil

    guard let pendingRestore else { return }
    if pendingRestore.ownsPasteboard {
      if restorePasteboard(pendingRestore.pasteboard, from: pendingRestore.contents) {
        logger.debug("Clipboard restored")
      } else {
        logger.error("Failed to restore clipboard")
      }
    }
    self.pendingRestore = nil
  }
}
