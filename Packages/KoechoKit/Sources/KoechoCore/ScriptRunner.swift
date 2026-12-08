import Foundation
import Synchronization
import os

public nonisolated enum ScriptRunnerError: Error, Equatable {
  case emptyScript
  case timeout
  case nonZeroExit(code: Int32, stderr: String)
  case emptyOutput
}

public nonisolated struct ScriptRunnerContext: Sendable {
  public var selection: String = ""
  public var selectionStart: String = ""
  public var selectionEnd: String = ""
  public var prompt: String = ""

  public init(
    selection: String = "",
    selectionStart: String = "",
    selectionEnd: String = "",
    prompt: String = ""
  ) {
    self.selection = selection
    self.selectionStart = selectionStart
    self.selectionEnd = selectionEnd
    self.prompt = prompt
  }
}

public nonisolated struct ScriptRunnerResult: Sendable, Equatable {
  public var output: String
  public var stderr: String

  public init(output: String, stderr: String) {
    self.output = output
    self.stderr = stderr
  }
}

public nonisolated final class ScriptRunner: Sendable {
  private static let stderrByteLimit = 128 * 1024

  public let timeout: TimeInterval
  public let killDelay: TimeInterval

  private let logger = Logger(subsystem: Logger.koechoSubsystem, category: "ScriptRunner")

  public init(timeout: TimeInterval = 30.0, killDelay: TimeInterval = 5.0) {
    self.timeout = timeout
    self.killDelay = killDelay
  }

  /// Run a shell command, passing `input` via stdin and returning stdout.
  ///
  /// `scriptPath` is passed directly to `/bin/sh -c` as a shell command string.
  /// Do not pass untrusted input as `scriptPath`.
  public func run(
    scriptPath: String,
    input: String,
    context: ScriptRunnerContext = ScriptRunnerContext()
  ) async throws -> ScriptRunnerResult {
    try Task.checkCancellation()
    guard !scriptPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      logger.error("Script command is empty")
      throw ScriptRunnerError.emptyScript
    }

    logger.info("Running script: \(scriptPath)")

    let process = makeProcess(
      scriptPath: scriptPath,
      context: context,
      parentEnvironment: ProcessInfo.processInfo.environment
    )

    let stdinPipe = Pipe()
    let stdoutPipe = Pipe()
    let stderrPipe = Pipe()
    process.standardInput = stdinPipe
    process.standardOutput = stdoutPipe
    process.standardError = stderrPipe

    let stdinWriter = PipeWriter(
      handle: stdinPipe.fileHandleForWriting, input: input, logger: logger)
    let stdoutCollector = PipeCollector(pipe: stdoutPipe)
    let stderrCollector = PipeCollector(pipe: stderrPipe, byteLimit: Self.stderrByteLimit + 1)

    let state = RunState()
    let timeout = self.timeout
    let killDelay = self.killDelay
    let logger = self.logger

    let result: ScriptRunnerResult = try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        @Sendable func finishIfReady(forceInterruption: Bool = false) {
          let stdoutData = stdoutCollector.outputIfFinished()
          let stderrData = stderrCollector.outputIfFinished()
          guard let completion = state.completeIfReady(
            outputFinished: stdoutData != nil && stderrData != nil,
            forceInterruption: forceInterruption
          ) else { return }

          stdinWriter.stop()
          stdoutCollector.stop()
          stderrCollector.stop()
          process.terminationHandler = nil

          if completion.cancelled {
            continuation.resume(throwing: CancellationError())
            return
          }

          if completion.timedOut {
            logger.error("Script timed out: \(scriptPath)")
            continuation.resume(throwing: ScriptRunnerError.timeout)
            return
          }

          let stdoutString = String(data: stdoutData ?? Data(), encoding: .utf8) ?? ""
          let stderrString = Self.diagnostic(from: stderrData ?? Data())
          if completion.exitCode != 0 {
            continuation.resume(throwing: ScriptRunnerError.nonZeroExit(
              code: completion.exitCode, stderr: stderrString))
            return
          }
          let output = stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
          if output.isEmpty {
            continuation.resume(throwing: ScriptRunnerError.emptyOutput)
          } else {
            continuation.resume(returning: ScriptRunnerResult(output: output, stderr: stderrString))
          }
        }

        @Sendable func interrupt() {
          stdinWriter.stop()
          if process.isRunning { process.terminate() }
          if state.hasExited {
            finishIfReady(forceInterruption: true)
            return
          }
          state.scheduleKill(after: killDelay) {
            if process.isRunning { Darwin.kill(process.processIdentifier, SIGKILL) }
            finishIfReady(forceInterruption: true)
          }
        }

        stdinWriter.setCloseHandler {
          state.recordInputClosed()
          finishIfReady()
        }
        state.setCancellationHandler { interrupt() }
        stdoutCollector.start { finishIfReady() }
        stderrCollector.start { finishIfReady() }
        process.terminationHandler = { terminatedProcess in
          let timedOut = state.recordExit(terminatedProcess.terminationStatus)
          finishIfReady(forceInterruption: timedOut)
        }

        do {
          try stdinWriter.prepareForLaunch()
          guard try state.launch({ try process.run() }) else {
            finishIfReady(forceInterruption: true)
            return
          }
          state.deliverCancellation()

          // Schedule timeout only after process is running (pid is valid)
          state.scheduleTimeout(after: timeout) {
            guard state.beginTimeout() else { return }
            interrupt()
          }

          stdinWriter.start()
        } catch {
          guard state.completeAfterLaunchFailure() else { return }
          stdinWriter.stop()
          stdoutCollector.stop()
          stderrCollector.stop()
          process.terminationHandler = nil
          logger.error("Failed to launch script: \(scriptPath), error: \(error)")
          continuation.resume(throwing: error)
        }
      }
    } onCancel: {
      state.requestCancellation()
    }

    logger.info("Script completed: \(scriptPath)")
    return result
  }

  private static func diagnostic(from data: Data) -> String {
    guard data.count > stderrByteLimit else {
      return (String(data: data, encoding: .utf8) ?? "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
    }
    let prefix = String(decoding: data.prefix(stderrByteLimit), as: UTF8.self)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return prefix.isEmpty ? "[stderr truncated]" : prefix + "\n[stderr truncated]"
  }

  func makeProcess(
    scriptPath: String,
    context: ScriptRunnerContext,
    parentEnvironment: [String: String]
  ) -> Process {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-c", scriptPath]
    // Avoid inheriting the app process cwd and private TCC-related variables.
    // Inheriting __CF_* values has triggered microphone permission prompts in child processes.
    process.currentDirectoryURL = FileManager.default.temporaryDirectory

    var env: [String: String] = [:]
    if let path = parentEnvironment["PATH"] { env["PATH"] = path }
    if let home = parentEnvironment["HOME"] { env["HOME"] = home }
    env["KOECHO_SELECTION"] = context.selection
    env["KOECHO_SELECTION_START"] = context.selectionStart
    env["KOECHO_SELECTION_END"] = context.selectionEnd
    env["KOECHO_PROMPT"] = context.prompt
    process.environment = env

    return process
  }
}

/// Thread-safe mutable state shared between timeout and termination handlers.
nonisolated private final class RunState: Sendable {
  private struct State {
    var didTimeout = false
    var didCancel = false
    var launched = false
    var cancellationDelivered = false
    var cancellationHandler: (@Sendable () -> Void)?
    var exitCode: Int32?
    var inputClosed = false
    var completed = false
    var timeoutWork: DispatchWorkItem?
    var killWork: DispatchWorkItem?
  }

  private let state = Mutex(State())

  func setCancellationHandler(_ handler: @escaping @Sendable () -> Void) {
    state.withLock { $0.cancellationHandler = handler }
  }

  func launch(_ launch: () throws -> Void) rethrows -> Bool {
    try state.withLock { state in
      guard !state.didCancel else { return false }
      try launch()
      state.launched = true
      return true
    }
  }

  func requestCancellation() {
    state.withLock { $0.didCancel = true }
    deliverCancellation()
  }

  func deliverCancellation() {
    let handler = state.withLock { state -> (@Sendable () -> Void)? in
      guard state.didCancel, state.launched, !state.completed,
        !state.cancellationDelivered else { return nil }
      state.cancellationDelivered = true
      return state.cancellationHandler
    }
    handler?()
  }

  func beginTimeout() -> Bool {
    state.withLock { state in
      guard !state.completed, !state.didCancel else { return false }
      state.didTimeout = true
      return true
    }
  }

  var hasExited: Bool { state.withLock { $0.exitCode != nil } }

  func recordExit(_ exitCode: Int32) -> Bool {
    state.withLock { state in
      state.exitCode = exitCode
      return state.didTimeout || state.didCancel
    }
  }

  func recordInputClosed() {
    state.withLock { $0.inputClosed = true }
  }

  func completeIfReady(outputFinished: Bool, forceInterruption: Bool)
    -> (timedOut: Bool, cancelled: Bool, exitCode: Int32)?
  {
    state.withLock { state in
      guard !state.completed else { return nil }
      if state.didTimeout || state.didCancel {
        guard forceInterruption else { return nil }
      } else {
        guard state.inputClosed, outputFinished, state.exitCode != nil else { return nil }
      }
      finish(&state)
      return (state.didTimeout, state.didCancel, state.exitCode ?? 0)
    }
  }

  func completeAfterLaunchFailure() -> Bool {
    state.withLock { state in
      guard !state.completed else { return false }
      finish(&state)
      return true
    }
  }

  private func finish(_ state: inout State) {
    state.completed = true
    state.cancellationHandler = nil
    state.timeoutWork?.cancel()
    state.timeoutWork = nil
    state.killWork?.cancel()
    state.killWork = nil
  }

  func scheduleTimeout(after delay: TimeInterval, execute: @escaping @Sendable () -> Void) {
    state.withLock { state in
      guard !state.completed else { return }
      let work = DispatchWorkItem(block: execute)
      state.timeoutWork = work
      DispatchQueue.global().asyncAfter(deadline: .now() + delay, execute: work)
    }
  }

  func scheduleKill(after delay: TimeInterval, execute: @escaping @Sendable () -> Void) {
    state.withLock { state in
      guard !state.completed, state.killWork == nil else { return }
      let work = DispatchWorkItem(block: execute)
      state.killWork = work
      DispatchQueue.global().asyncAfter(deadline: .now() + delay, execute: work)
    }
  }

}

nonisolated private final class PipeWriter: Sendable {
  private let offset = Mutex<Int?>(0)
  private let input: Data
  private let handle: FileHandle
  private let source: any DispatchSourceWrite
  private let logger: Logger

  init(handle: FileHandle, input: String, logger: Logger) {
    self.input = Data(input.utf8)
    self.logger = logger
    self.handle = handle
    source = DispatchSource.makeWriteSource(fileDescriptor: handle.fileDescriptor, queue: .global())
    source.setEventHandler { [weak self] in
      guard let self, self.writeNextChunk() else { return }
      self.stop()
    }
  }

  func setCloseHandler(_ onClosed: @escaping @Sendable () -> Void) {
    source.setCancelHandler { [handle] in
      try? handle.close()
      onClosed()
    }
  }

  func prepareForLaunch() throws {
    let fd = handle.fileDescriptor
    let flags = fcntl(fd, F_GETFL)
    // A closed pipe raises SIGPIPE even when the write returns an error.
    guard flags != -1, fcntl(fd, F_SETFL, flags | O_NONBLOCK) != -1,
      fcntl(fd, F_SETNOSIGPIPE, 1) != -1
    else {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
  }

  func start() {
    source.activate()
  }

  func stop() {
    offset.withLock { $0 = nil }
    source.cancel()
    // An inactive source must be activated before it can run its cancel handler.
    source.activate()
  }

  private func writeNextChunk() -> Bool {
    offset.withLock { offset in
      guard let start = offset else { return false }
      guard start < input.count else { return true }

      let length = min(64 * 1024, input.count - start)
      let (written, errorCode) = input.withUnsafeBytes { bytes in
        let written = Darwin.write(handle.fileDescriptor, bytes.baseAddress!.advanced(by: start), length)
        return (written, errno)
      }
      if written > 0 {
        offset = start + written
        return offset == input.count
      }
      if written < 0 {
        if errorCode == EAGAIN || errorCode == EINTR { return false }
        logger.debug("Script stdin write ended: errno \(errorCode)")
      }
      return true
    }
  }
}

/// Nonblocking reads keep both pipe draining and shutdown independent of child EOF.
nonisolated private final class PipeCollector: Sendable {
  private struct State {
    var data = Data()
    var finished = false
    var stopped = false
  }

  private let state = Mutex(State())
  private let pipe: Pipe
  private let byteLimit: Int
  private let source: any DispatchSourceRead

  init(pipe: Pipe, byteLimit: Int = .max) {
    self.pipe = pipe
    self.byteLimit = byteLimit
    let fd = pipe.fileHandleForReading.fileDescriptor
    _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
    source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .global())
    source.setCancelHandler { try? pipe.fileHandleForReading.close() }
  }

  func start(onFinished: @escaping @Sendable () -> Void) {
    source.setEventHandler { [weak self] in
      guard let self else { return }
      let finished = self.state.withLock { state in
        guard !state.stopped && !state.finished else { return false }
        var buffer = [UInt8](repeating: 0, count: 4096)
        // Limit each callback so shutdown can always acquire this lock.
        for _ in 0..<64 {
          let count = Darwin.read(self.pipe.fileHandleForReading.fileDescriptor, &buffer, buffer.count)
          if count > 0 {
            let retainedCount = min(count, self.byteLimit - state.data.count)
            if retainedCount > 0 {
              state.data.append(contentsOf: buffer.prefix(retainedCount))
            }
          } else if count == 0 {
            state.finished = true
            return true
          } else if errno == EINTR {
            continue
          } else {
            return false
          }
        }
        return false
      }
      if finished {
        self.source.cancel()
        onFinished()
      }
    }
    source.resume()
  }

  func outputIfFinished() -> Data? {
    state.withLock { $0.finished ? $0.data : nil }
  }

  func stop() {
    state.withLock { $0.stopped = true }
    source.setEventHandler(handler: nil)
    source.cancel()
  }
}
