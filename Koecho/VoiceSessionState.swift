import Foundation

struct VoiceSessionState {
  enum Restart {
    case idle
    case requested(UUID)
    case running(UUID)
    case activated(UUID, session: UUID)
  }

  enum Capture {
    case originalInterval(UUID)
    case laterInterval(UUID)

    var session: UUID {
      switch self {
      case .originalInterval(let session), .laterInterval(let session): session
      }
    }
  }

  enum Preview {
    case listening(Restart)
    case captured(Capture, Restart)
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
    case receivePreview
    case advancePastPreview(UUID, deletedPreview: Bool)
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

  func acceptsFinal(from session: UUID) -> Bool {
    guard case .captured(let capture, _) = preview, capture.session == session else { return true }
    if case .laterInterval = capture { return stop != nil }
    return false
  }

  @discardableResult
  mutating func transition(_ action: Action) -> Bool {
    switch action {
    case .protectPreview(let session):
      preview = .captured(.originalInterval(session), .idle)
    case .receivePreview:
      if case .captured = preview { return false }
      if case .restarted = preview { preview = .listening(.idle) }
    case .advancePastPreview(let session, let deletedPreview):
      if case .captured(let capture, let restart) = preview, capture.session == session {
        guard stop != nil else { return false }
        if case .originalInterval = capture {
          guard deletedPreview else { return false }
          preview = .captured(.laterInterval(session), restart)
        }
      }
    case .receiveFinal(let session):
      guard acceptsFinal(from: session) else { return false }
      if case .captured(let capture, _) = preview, capture.session == session { return true }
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
    case .captured(let capture, _):
      preview = .captured(capture, restart)
    }
  }
}
