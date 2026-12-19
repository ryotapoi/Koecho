import Foundation
import KoechoCore

@MainActor
public final class AudioInputExclusiveAccess {
  public static let shared = AudioInputExclusiveAccess()

  public var isInUse: Bool { !recognitionIDs.isEmpty || activeMonitor != nil }
  private var recognitionIDs: Set<UUID> = []
  private var activeMonitor: (id: AsyncOperationToken, onAcquire: () -> Void)?
  private var resumeOwner = AsyncOperationOwner()
  private var releaseHandler: (() -> Void)?

  /// Acquire audio input. Stops any active level monitor first.
  @discardableResult
  public func acquire() -> UUID {
    let id = UUID()
    recognitionIDs.insert(id)
    activeMonitor?.onAcquire()
    return id
  }

  /// Release recognition input after its capture has stopped.
  public func release(_ id: UUID) {
    guard recognitionIDs.remove(id) != nil, recognitionIDs.isEmpty else { return }
    releaseHandler?()
  }

  func resumeMonitoringOnRelease(_ handler: @escaping () -> Void) -> AsyncOperationToken {
    let token = resumeOwner.begin()
    releaseHandler = handler
    return token
  }

  func cancelMonitoringResume(_ token: AsyncOperationToken) {
    resumeOwner.applyIfCurrent(token) {
      resumeOwner.invalidate()
      releaseHandler = nil
    }
  }

  /// Register the active capture separately from the pending monitoring request.
  func markAsActive(id: AsyncOperationToken, onAcquire handler: @escaping () -> Void) {
    activeMonitor = (id, handler)
  }

  func clearActive(_ id: AsyncOperationToken) {
    id.applyIfCurrent(activeMonitor?.id) { activeMonitor = nil }
  }
}
