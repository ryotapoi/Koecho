import Foundation
import HaasCoreML
import KoechoCore

public struct HaasUpdate: Equatable, Sendable {
  public let committed: [String]
  public let open: String

  public init(committed: [String], open: String) {
    self.committed = committed
    self.open = open
  }
}

public actor HaasRecognizer {
  public static let shared = HaasRecognizer(directory: defaultDirectory)
  public static let defaultDirectory = URL.applicationSupportDirectory
    .appending(path: "Koecho-Haas/Haas-ja-v1.5-fp16", directoryHint: .isDirectory)
  private static let chunk = 2
  private static let right = 12

  private struct Model: @unchecked Sendable {
    let transcriber: HaasTranscriber
  }

  private let directory: URL
  private var loading: Task<Model, any Error>?
  private var loadOwner = AsyncOperationOwner()
  private var lastSession: Task<Void, any Error>?
  public private(set) var isLoaded = false

  public init(directory: URL) {
    self.directory = directory
  }

  public func load() async throws {
    let task = loading ?? startLoading()
    guard let token = loadOwner.current else { return }
    let result = await task.result
    loadOwner.applyIfCurrent(token) {
      switch result {
      case .success: isLoaded = true
      case .failure: loading = nil
      }
    }
    _ = try result.get()
  }

  public func transcribe(
    _ audio: AsyncStream<[Float]>, onUpdate: @escaping @Sendable (HaasUpdate) async -> Void
  ) async throws {
    let loading = loading ?? startLoading()
    let previous = lastSession
    let session = Task {
      let model = try await loading.value
      _ = await previous?.result
      try Task.checkCancellation()
      try await Self.run(model, audio: audio, onUpdate: onUpdate)
    }
    lastSession = session
    try await withTaskCancellationHandler {
      try await session.value
    } onCancel: {
      session.cancel()
    }
  }

  private func startLoading() -> Task<Model, any Error> {
    _ = loadOwner.begin()
    let task = Task { [directory] in
      let transcriber = try await HaasTranscriber.load(directory: directory, computeUnits: .cpuAndGPU)
      try await transcriber.prepare(streaming: true, chunk: Self.chunk, right: Self.right)
      return Model(transcriber: transcriber)
    }
    loading = task
    return task
  }

  private static func run(
    _ model: Model, audio: AsyncStream<[Float]>, onUpdate: @Sendable (HaasUpdate) async -> Void
  ) async throws {
    let live = try LiveSession(
      transcriber: model.transcriber, method: .stream, chunk: chunk, right: right, mode: "verbatim")
    var committedCount = 0
    var open = ""

    func report() async {
      let committed = live.phrases.dropFirst(committedCount).map(\.text)
      let openText = live.done ? "" : live.openText
      guard !committed.isEmpty || openText != open else { return }
      committedCount = live.phrases.count
      open = openText
      await onUpdate(HaasUpdate(committed: committed, open: openText))
    }

    for await samples in audio {
      try live.push(samples)
      while try await live.step() {
        try Task.checkCancellation()
        await report()
      }
    }
    try Task.checkCancellation()
    _ = try await live.flush()
    await report()
  }
}
