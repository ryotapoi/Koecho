import Foundation

struct VoiceSessionState {
  enum Restart {
    case idle
    case requested(UUID)
    case running(UUID)
    case activated(UUID, session: UUID)
  }

  enum Preview {
    case listening(Restart)
    case captured(session: UUID, Restart)
    case restarted
  }

  enum Stop {
    case recognition(UUID)
    case panel(UUID)

    var id: UUID {
      switch self {
      case .recognition(let id), .panel(let id): id
      }
    }
  }

  enum Action {
    case protectPreview(UUID)
    case hearVoice
    case receivePreview
    case receiveFinal(UUID)
    case requestRestart(UUID)
    case startRestart(UUID)
    case activateRestart(UUID)
    case finishRestart(UUID, session: UUID, succeeded: Bool)
    case stop(Stop)
    case finishStop(UUID)
    case abandonRestart
  }

  private var preview: Preview = .listening(.idle)
  private(set) var stop: Stop?

  var suppressesReplacement: Bool {
    if case .panel = stop { return true }
    return false
  }

  private var restart: Restart {
    switch preview {
    case .listening(let restart), .captured(_, let restart): restart
    case .restarted: .idle
    }
  }

  var isRestarting: Bool {
    if case .idle = restart { return false }
    return true
  }

  func isCapturedSession(_ session: UUID) -> Bool {
    guard case .captured(let capturedSession, _) = preview else { return false }
    return capturedSession == session
  }

  @discardableResult
  mutating func transition(_ action: Action) -> Bool {
    switch action {
    case .protectPreview(let session):
      preview = .captured(session: session, .idle)
    case .hearVoice:
      if case .restarted = preview { preview = .listening(.idle) }
    case .receivePreview:
      if case .captured = preview { return false }
      if case .restarted = preview { preview = .listening(.idle) }
    case .receiveFinal(let session):
      guard !isCapturedSession(session) else { return false }
      preview = .listening(restart)
    case .requestRestart(let id):
      guard stop == nil, case .idle = restart else { return false }
      if case .restarted = preview { return false }
      setRestart(.requested(id))
    case .startRestart(let id):
      guard case .requested(let requested) = restart, requested == id else { return false }
      setRestart(.running(id))
    case .activateRestart(let session):
      guard case .running(let id) = restart else { return false }
      setRestart(.activated(id, session: session))
    case .finishRestart(let id, let session, let succeeded):
      switch restart {
      case .activated(let active, let activatedSession) where active == id && activatedSession == session && succeeded:
        preview = .restarted
      case .activated(let active, _), .running(let active):
        guard active == id, !succeeded else { return false }
        setRestart(.idle)
      default:
        return false
      }
    case .stop(let operation):
      guard stop == nil else { return false }
      stop = operation
      setRestart(.idle)
    case .finishStop(let id):
      guard stop?.id == id else { return false }
      stop = nil
    case .abandonRestart:
      setRestart(.idle)
    }
    return true
  }

  private mutating func setRestart(_ restart: Restart) {
    switch preview {
    case .listening, .restarted:
      preview = .listening(restart)
    case .captured(let session, _):
      preview = .captured(session: session, restart)
    }
  }
}
