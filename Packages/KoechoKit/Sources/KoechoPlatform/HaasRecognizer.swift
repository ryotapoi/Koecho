import CoreML
import Foundation
import HaasCoreML
import KoechoCore

struct HaasUpdate: Equatable, Sendable {
  let committed: [String]
  let open: String

  init(committed: [String], open: String) {
    self.committed = committed.map(Self.withFullwidthMarks)
    self.open = Self.withFullwidthMarks(open)
  }

  private static func withFullwidthMarks(_ text: String) -> String {
    text.replacing("?", with: "？").replacing("!", with: "！")
  }
}

protocol HaasRecognizing: Actor {
  var isLoaded: Bool { get }
  func load() async throws
  func transcribe(
    _ audio: AsyncStream<[Float]>, lookahead: HaasLookahead, onUpdate: @escaping @Sendable (HaasUpdate) async -> Void
  ) async throws
}

private extension HaasLookahead {
  var frames: (chunk: Int, right: Int) {
    switch self {
    case .short: (1, 6)
    case .standard: (2, 8)
    case .long: (2, 12)
    }
  }
}

actor HaasRecognizer: HaasRecognizing {
  private struct Model: @unchecked Sendable {
    let transcriber: HaasTranscriber
  }

  nonisolated let directory: URL
  private var loading: Task<Model, any Error>?
  private var loadOwner = AsyncOperationOwner()
  private var lastSession: Task<Void, any Error>?
  private(set) var isLoaded = false

  init(directory: URL) { self.directory = directory }

  func unload() {
    loadOwner.invalidate()
    loading = nil
    isLoaded = false
  }

  func load() async throws {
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
    try Task.checkCancellation()
  }

  func transcribe(
    _ audio: AsyncStream<[Float]>, lookahead: HaasLookahead, onUpdate: @escaping @Sendable (HaasUpdate) async -> Void
  ) async throws {
    try Task.checkCancellation()
    let loading = loading ?? startLoading()
    let previous = lastSession
    let session = Task {
      let model = try await loading.value
      _ = await previous?.result
      try Task.checkCancellation()
      try await Self.run(model, audio: audio, lookahead: lookahead, onUpdate: onUpdate)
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
      let transcriber = try await HaasTranscriber.load(directory: directory, computeUnits: .cpuAndNeuralEngine)
      for lookahead in HaasLookahead.allCases {
        let frames = lookahead.frames
        try await transcriber.prepare(streaming: true, chunk: frames.chunk, right: frames.right)
      }
      return Model(transcriber: transcriber)
    }
    loading = task
    return task
  }

  private static func run(
    _ model: Model, audio: AsyncStream<[Float]>, lookahead: HaasLookahead,
    onUpdate: @Sendable (HaasUpdate) async -> Void
  ) async throws {
    let frames = lookahead.frames
    let live = try LiveSession(
      transcriber: model.transcriber, method: .stream, chunk: frames.chunk, right: frames.right, mode: "verbatim")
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
