import Foundation
import Testing

@testable import KoechoCore

nonisolated struct ScriptRunnerTests {
  private func makeScript(_ content: String) throws -> String {
    let dir = FileManager.default.temporaryDirectory
    let path = dir.appendingPathComponent("koecho-test-\(UUID().uuidString).sh").path
    try ("#!/bin/sh\n" + content).write(toFile: path, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o755],
      ofItemAtPath: path
    )
    return path
  }

  @Test func trimsWhitespace() async throws {
    let path = try makeScript("echo '  trimmed  '")
    defer { try? FileManager.default.removeItem(atPath: path) }

    let runner = ScriptRunner()
    let result = try await runner.run(command: .init(configuredText: path), input: "")

    #expect(result.output == "trimmed")
  }

  @Test func capturesStderr() async throws {
    let path = try makeScript("echo 'output' && echo 'debug info' >&2")
    defer { try? FileManager.default.removeItem(atPath: path) }

    let runner = ScriptRunner()
    let result = try await runner.run(command: .init(configuredText: path), input: "")

    #expect(result.output == "output")
    #expect(result.stderr == "debug info")
  }

  @Test func capturesShortLivedTransformation() async throws {
    let result = try await ScriptRunner().run(command: .init(configuredText: "tr a-z A-Z"), input: "original")

    #expect(result.output == "ORIGINAL")
  }

  @Test func passesLargeUTF8InputWithoutTruncation() async throws {
    let input = String(repeating: "日本語🗣 line\n", count: 100000) + "end"
    let result = try await ScriptRunner().run(command: .init(configuredText: "cat"), input: input)
    #expect(result.output == input)
  }

  @Test func deliversAllStdinAfterDirectShellExits() async throws {
    let fixture = try StdinHolderFixture()
    defer { try? FileManager.default.removeItem(at: fixture.directory) }
    let input = String(repeating: "日本語🗣", count: 100000)
    let task = Task {
      try await ScriptRunner(timeout: 4).run(
        command: .init(configuredText: fixture.command(redirectOutput: true)), input: input)
    }

    let readerPID = await fixture.waitUntilReady()
    #expect(readerPID != nil)
    if let shellPID = fixture.shellProcessID {
      #expect(await fixture.waitForExit(shellPID))
    } else {
      Issue.record("Missing direct shell PID")
    }
    #expect(fixture.releaseReader())
    let result = await task.result
    if let readerPID { #expect(await fixture.waitForExit(readerPID)) }
    #expect(try result.get().output == "done")
    let receivedInput = try #require(fixture.receivedInput)
    #expect(receivedInput.count == input.utf8.count)
    let matchesInput = receivedInput.elementsEqual(input.utf8)
    #expect(matchesInput)
  }

  @Test(arguments: ["success", "nonzero", "empty"])
  func earlyStdinClosurePreservesExitResult(resultKind: String) async throws {
    let inputBeyondPipeCapacity = String(repeating: "日本語🗣", count: 100000)
    let command = "exec 0<&-; \(resultKind == "empty" ? ":" : "printf done"); printf diagnostic >&2; exit \(resultKind == "nonzero" ? 2 : 0)"
    let runner = ScriptRunner()
    switch resultKind {
    case "success":
      let result = try await runner.run(command: .init(configuredText: command), input: inputBeyondPipeCapacity)
      #expect(result == ScriptRunnerResult(output: "done", stderr: "diagnostic"))
    case "nonzero":
      await #expect(throws: ScriptRunnerError.nonZeroExit(code: 2, stderr: "diagnostic")) {
        try await runner.run(command: .init(configuredText: command), input: inputBeyondPipeCapacity)
      }
    default:
      await #expect(throws: ScriptRunnerError.emptyOutput) {
        try await runner.run(command: .init(configuredText: command), input: inputBeyondPipeCapacity)
      }
    }
  }

  @Test func repeatsShortLivedCustomScripts() async throws {
    let runner = ScriptRunner(timeout: 5, killDelay: 0.1)
    for _ in 0..<30 {
      let result = try await runner.run(command: .init(configuredText: "tr a-z A-Z"), input: "original")
      #expect(result.output == "ORIGINAL")
      await #expect(throws: ScriptRunnerError.nonZeroExit(code: 2, stderr: "error")) {
        try await runner.run(command: .init(configuredText: "printf error >&2; exit 2"), input: "")
      }
      await #expect(throws: ScriptRunnerError.emptyOutput) {
        try await runner.run(command: .init(configuredText: ":"), input: "")
      }
    }
  }

  @Test func escalatesTimeoutWhenTermIsIgnored() async throws {
    await #expect(throws: ScriptRunnerError.timeout) {
      try await ScriptRunner(timeout: 0.1, killDelay: 0.1).run(
        command: .init(configuredText: "trap '' TERM; while :; do :; done"), input: "")
    }
  }

  @Test func capturesOrderedOutputBeyondPipeCapacity() async throws {
    let result = try await ScriptRunner().run(
      command: .init(configuredText: "awk 'BEGIN { for (i = 0; i < 20000; i++) { print i; print i > \"/dev/stderr\" } }'"),
      input: ""
    )
    let expected = (0..<20000).map(String.init).joined(separator: "\n")

    #expect(result.output == expected)
    #expect(result.stderr == expected)
  }

  @Test func preservesCompleteStderrAtTheCaptureLimit() async throws {
    let prefixCount = 128 * 1024 - "あ".utf8.count
    let result = try await ScriptRunner().run(
      command: .init(
        configuredText: #"/usr/bin/perl -e 'print "output"; print STDERR ("x" x \#(prefixCount)) . "\xE3\x81\x82"'"#),
      input: ""
    )

    let expected = String(repeating: "x", count: prefixCount) + "あ"
    #expect(result.stderr == expected)
  }

  @Test(arguments: [0, 23])
  func reportsTruncatedStderrAfterDrainingBothPipes(exitCode: Int32) async throws {
    let prefixCount = 128 * 1024 - 1
    let command = #"""
      /usr/bin/perl -e '
      print STDERR ("x" x \#(prefixCount)) . "\xE3\x81\x82";
      for (1..40000) {
        print "body\n";
        print STDERR "tail\n";
      }
      print "done";
      exit \#(exitCode);'
      """#
    let expectedDiagnostic = String(repeating: "x", count: prefixCount) + "�\n[stderr truncated]"

    let runner = ScriptRunner()
    if exitCode == 0 {
      let result = try await runner.run(command: .init(configuredText: command), input: "")
      let expectedOutput = String(repeating: "body\n", count: 40000) + "done"
      #expect(result.output == expectedOutput)
      #expect(result.stderr == expectedDiagnostic)
    } else {
      await #expect(
        throws: ScriptRunnerError.nonZeroExit(code: exitCode, stderr: expectedDiagnostic)
      ) {
        try await runner.run(command: .init(configuredText: command), input: "")
      }
    }
  }

  @Test func passesKoechoEnvironmentVariables() async throws {
    let path = try makeScript(
      "echo \"$KOECHO_SELECTION|$KOECHO_SELECTION_START|$KOECHO_SELECTION_END|$KOECHO_PROMPT\""
    )
    defer { try? FileManager.default.removeItem(atPath: path) }

    let runner = ScriptRunner()
    let context = ScriptRunnerContext(
      selection: "selected text",
      selectionStart: "10",
      selectionEnd: "22",
      prompt: "make it better"
    )
    let result = try await runner.run(command: .init(configuredText: path), input: "", context: context)

    #expect(result.output == "selected text|10|22|make it better")
  }

  @Test func doesNotLeakTCCVariables() throws {
    let parentEnvironment = [
      "PATH": "/koecho-test/path",
      "HOME": "/koecho-test/home",
      "__CF_USER_TEXT_ENCODING": "koecho-test-encoding",
      "__CF_TEST_SENTINEL": "koecho-test-private",
      "KOECHO_TEST_UNRELATED": "koecho-test-unrelated",
    ]
    let process = ScriptRunner().makeProcess(
      command: .init(configuredText: "/usr/bin/env"),
      context: ScriptRunnerContext(),
      parentEnvironment: parentEnvironment
    )
    #expect(process.environment == [
      "PATH": "/koecho-test/path",
      "HOME": "/koecho-test/home",
      "KOECHO_SELECTION": "",
      "KOECHO_SELECTION_START": "",
      "KOECHO_SELECTION_END": "",
      "KOECHO_PROMPT": "",
    ])

    let outputPipe = Pipe()
    defer { try? outputPipe.fileHandleForReading.close() }
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = outputPipe
    try process.run()
    let output = outputPipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    #expect(process.terminationStatus == 0)

    let lines = try #require(String(data: output, encoding: .utf8)).split(separator: "\n")
    let childEnvironment = Dictionary(uniqueKeysWithValues: lines.map { line in
      let parts = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
      return (String(parts[0]), String(parts[1]))
    })
    #expect(childEnvironment.keys.filter { $0.hasPrefix("__CF_") }.isEmpty)
    #expect(childEnvironment["KOECHO_TEST_UNRELATED"] == nil)
    #expect(childEnvironment["PATH"] == "/koecho-test/path")
    #expect(childEnvironment["HOME"] == "/koecho-test/home")
  }

  @Test func scriptNotFound() async throws {
    let runner = ScriptRunner()

    await #expect {
      try await runner.run(command: .init(configuredText: "/nonexistent/script.sh"), input: "")
    } throws: { error in
      guard let scriptError = error as? ScriptRunnerError,
        case .nonZeroExit(let code, let stderr) = scriptError
      else { return false }
      return code == 127 && !stderr.isEmpty
    }
  }

  @Test func emptyScript() async throws {
    let runner = ScriptRunner()

    await #expect(throws: ScriptRunnerError.emptyScript) {
      try await runner.run(command: .init(configuredText: ""), input: "")
    }
    await #expect(throws: ScriptRunnerError.emptyScript) {
      try await runner.run(command: .init(configuredText: "   "), input: "")
    }
  }

  @Test func nonZeroExitNoStderr() async throws {
    let path = try makeScript("exit 1")
    defer { try? FileManager.default.removeItem(atPath: path) }

    let runner = ScriptRunner()

    await #expect(throws: ScriptRunnerError.nonZeroExit(code: 1, stderr: "")) {
      try await runner.run(command: .init(configuredText: path), input: "")
    }
  }

  @Test func nonZeroExitWithStderr() async throws {
    let path = try makeScript("echo 'error msg' >&2; exit 2")
    defer { try? FileManager.default.removeItem(atPath: path) }

    let runner = ScriptRunner()

    await #expect(throws: ScriptRunnerError.nonZeroExit(code: 2, stderr: "error msg")) {
      try await runner.run(command: .init(configuredText: path), input: "")
    }
  }

  @Test func whitespaceOnlyOutput() async throws {
    let path = try makeScript("echo '   '")
    defer { try? FileManager.default.removeItem(atPath: path) }

    let runner = ScriptRunner()

    await #expect(throws: ScriptRunnerError.emptyOutput) {
      try await runner.run(command: .init(configuredText: path), input: "")
    }
  }

  @Test func cancellationBeforeLaunchDoesNotRunCommand() async throws {
    let marker = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: marker) }
    let task = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return try await ScriptRunner().run(command: .init(configuredText: "touch '\(marker.path)'"), input: "")
    }
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(!FileManager.default.fileExists(atPath: marker.path))
  }

  @Test(arguments: [false, true])
  func cancellationStopsOwnedProcess(ignoresTERM: Bool) async throws {
    let marker = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: marker) }
    try Data().write(to: marker)
    let command = "\(ignoresTERM ? "trap '' TERM; " : "")echo $$ > '\(marker.path)'; while :; do :; done"
    let task = Task { try await ScriptRunner(timeout: 20, killDelay: 0.1).run(command: .init(configuredText: command), input: "") }
    defer { task.cancel() }
    let processID = try await waitForProcessID(in: marker)
    let pid = try #require(processID)
    let start = ContinuousClock.now
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
    let exitDeadline = ContinuousClock.now + .seconds(5)
    while kill(pid, 0) == 0, ContinuousClock.now < exitDeadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(start.duration(to: .now) < .seconds(5))
    #expect(kill(pid, 0) == -1 && errno == ESRCH)
  }

  @Test func cancellationDoesNotWaitForChildHeldPipeEOF() async throws {
    let marker = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: marker) }
    let task = Task {
      try await ScriptRunner(timeout: 20, killDelay: 0.1).run(
        command: .init(configuredText: "sleep 3 & echo ready > '\(marker.path)'; printf done"), input: "")
    }
    defer { task.cancel() }
    let deadline = ContinuousClock.now + .seconds(5)
    while !FileManager.default.fileExists(atPath: marker.path), ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(FileManager.default.fileExists(atPath: marker.path))
    let start = ContinuousClock.now
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(start.duration(to: .now) < .seconds(2))
  }

  @Test func cancellationInterruptsLargeStdinWrite() async throws {
    let marker = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: marker) }
    let input = String(repeating: "日本語🗣", count: 100000)
    let task = Task {
      try await ScriptRunner(timeout: 20, killDelay: 0.1).run(
        command: .init(configuredText: "echo $$ > '\(marker.path)'; while :; do :; done"), input: input)
    }
    defer { task.cancel() }
    let processID = try await waitForProcessID(in: marker)
    let pid = try #require(processID)
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
    let exitDeadline = ContinuousClock.now + .seconds(5)
    while kill(pid, 0) == 0, ContinuousClock.now < exitDeadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(kill(pid, 0) == -1 && errno == ESRCH)
  }

  private func waitForProcessID(in marker: URL) async throws -> Int32? {
    let deadline = ContinuousClock.now + .seconds(5)
    while ContinuousClock.now < deadline {
      if let contents = try? String(contentsOf: marker, encoding: .utf8),
        let pid = Int32(contents.trimmingCharacters(in: .whitespacesAndNewlines))
      {
        return pid
      }
      try await Task.sleep(for: .milliseconds(10))
    }
    return nil
  }

  @Test func timeoutInterruptsLargeStdinWrite() async throws {
    await #expect(throws: ScriptRunnerError.timeout) {
      try await ScriptRunner(timeout: 0.1, killDelay: 0.1).run(
        command: .init(configuredText: "trap '' TERM; while :; do :; done"),
        input: String(repeating: "日本語🗣", count: 100000))
    }
  }

  @Test(arguments: [false, true])
  func interruptionDoesNotWaitForDescendantHoldingStdin(cancel: Bool) async throws {
    let runner = ScriptRunner(timeout: cancel ? 10 : 1, killDelay: 0.1)
    let input = String(repeating: "日本語🗣", count: 100000)

    for redirectOutput in [false, true] {
      let fixture = try StdinHolderFixture()
      defer { try? FileManager.default.removeItem(at: fixture.directory) }
      let task = Task {
        try await runner.run(command: .init(configuredText: fixture.command(redirectOutput: redirectOutput)), input: input)
      }
      let pid = await fixture.waitUntilReady()
      #expect(pid != nil)
      if cancel { task.cancel() }

      switch await task.result {
      case .success:
        Issue.record("Expected script interruption")
      case .failure(let error):
        if cancel {
          #expect(error is CancellationError)
        } else {
          #expect(error as? ScriptRunnerError == .timeout)
        }
      }

      #expect(pid.map { kill($0, 0) == 0 } == true)
      #expect(fixture.receivedInput == nil)
      #expect(fixture.releaseReader())
      if let pid { #expect(await fixture.waitForExit(pid)) }
      #expect(fixture.receivedInput.map { $0.count < input.utf8.count } == true)
    }
  }

  @Test func cancellationRacingLaunchAndExitCompletesOnce() async {
    for _ in 0..<40 {
      let task = Task { try await ScriptRunner(timeout: 2, killDelay: 0.1).run(command: .init(configuredText: "cat"), input: "original") }
      await Task.yield()
      task.cancel()
      do {
        #expect(try await task.value.output == "original")
      } catch {
        #expect(error is CancellationError)
      }
    }
  }

  @Test(arguments: [
    "sleep 2 & printf done",
    "sleep 2 >&2 & printf done; while :; do :; done",
    "sleep 2 2>/dev/null & printf done; while :; do :; done",
    "sleep 2 >/dev/null & printf done; while :; do :; done",
  ])
  func timeoutIncludesChildHeldPipes(command: String) async throws {
    let start = ContinuousClock.now
    await #expect(throws: ScriptRunnerError.timeout) {
      try await ScriptRunner(timeout: 0.2, killDelay: 0.1).run(command: .init(configuredText: command), input: "")
    }
    let elapsed = start.duration(to: .now)
    print("F5 command=\(command) elapsed=\(elapsed) result=timeout")
    #expect(elapsed < .seconds(1.5))
  }

  @Test func timeout() async throws {
    let path = try makeScript("sleep 10")
    defer { try? FileManager.default.removeItem(atPath: path) }

    let runner = ScriptRunner(timeout: 0.5, killDelay: 0.5)

    await #expect(throws: ScriptRunnerError.timeout) {
      try await runner.run(command: .init(configuredText: path), input: "")
    }
  }

  @Test func multilineInput() async throws {
    let path = try makeScript("cat")
    defer { try? FileManager.default.removeItem(atPath: path) }

    let runner = ScriptRunner()
    let input = "line1\nline2\nline3"
    let result = try await runner.run(command: .init(configuredText: path), input: input)

    #expect(result.output == input)
  }

  @Test func currentDirectoryIsTmpDir() async throws {
    let path = try makeScript("pwd -P")
    defer { try? FileManager.default.removeItem(atPath: path) }

    let runner = ScriptRunner()
    let result = try await runner.run(command: .init(configuredText: path), input: "")

    // pwd -P resolves /var → /private/var, but FileManager does not
    let tmpDir = FileManager.default.temporaryDirectory.path
    #expect(
      result.output == tmpDir || result.output == "/private" + tmpDir
    )
  }

  @Test func scriptPathWithSpacesAndArguments() async throws {
    let dir = FileManager.default.temporaryDirectory
    let path = dir.appendingPathComponent("koecho test script \(UUID().uuidString).sh").path
    try ("#!/bin/sh\necho \"args: $@\"").write(
      toFile: path, atomically: true, encoding: .utf8
    )
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o755],
      ofItemAtPath: path
    )
    defer { try? FileManager.default.removeItem(atPath: path) }

    let runner = ScriptRunner()
    let result = try await runner.run(command: .init(configuredText: "'\(path)' arg1 arg2"), input: "")

    #expect(result.output == "args: arg1 arg2")
  }
}

nonisolated private struct StdinHolderFixture: Sendable {
  let directory = FileManager.default.temporaryDirectory
    .appendingPathComponent("koecho-stdin-holder-\(UUID().uuidString)")

  func command(redirectOutput: Bool) -> String {
    let path = directory.path.replacingOccurrences(of: "'", with: "'\\''")
    let outputRedirection = redirectOutput ? ">/dev/null 2>&1 " : ""
    // POSIX shells may redirect stdin of asynchronous commands to /dev/null.
    return """
      cd '\(path)' || exit 1
      printf '%s' "$$" > shell
      exec 3<&0
      trap '' TERM
      /usr/bin/perl hold.pl <&3 3<&- \(outputRedirection)&
      printf done
      """
  }

  var shellProcessID: Int32? { processID(in: "shell") }

  var receivedInput: Data? {
    try? Data(contentsOf: directory.appendingPathComponent("received"))
  }

  func waitUntilReady() async -> Int32? {
    let deadline = ContinuousClock.now + .seconds(2)
    while ContinuousClock.now < deadline {
      if let pid = processID(in: "ready") { return pid }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return nil
  }

  func waitForExit(_ pid: Int32) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(5)
    while kill(pid, 0) == 0, ContinuousClock.now < deadline {
      try? await Task.sleep(for: .milliseconds(10))
    }
    return kill(pid, 0) == -1 && errno == ESRCH
  }

  func releaseReader() -> Bool {
    let release = directory.appendingPathComponent("release")
    return FileManager.default.createFile(atPath: release.path, contents: nil)
  }

  private func processID(in file: String) -> Int32? {
    let path = directory.appendingPathComponent(file)
    guard let value = try? String(contentsOf: path, encoding: .utf8) else { return nil }
    return Int32(value)
  }

  init() throws {
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    let script = """
      use strict;
      use warnings;
      use IO::Select;
      die "stdin is not a pipe" unless -p STDIN;
      open(my $ready, '>', 'ready.tmp') or die $!;
      print $ready $$;
      close($ready) or die $!;
      rename('ready.tmp', 'ready') or die $!;
      for (1..200) {
        last if -e 'release';
        select(undef, undef, undef, 0.02);
      }
      open(my $received, '>:raw', 'received.tmp') or die $!;
      if (-e 'release') {
        my $reader = IO::Select->new(\\*STDIN);
        for (1..64) {
          die "stdin remained open" unless $reader->can_read(0.25);
          my $count = sysread(STDIN, my $bytes, 65536);
          die $! unless defined($count);
          last if $count == 0;
          print $received $bytes or die $!;
          die "stdin did not reach EOF" if $_ == 64;
        }
      }
      close($received) or die $!;
      rename('received.tmp', 'received') or die $!;
      """
    do {
      try script.write(
        to: directory.appendingPathComponent("hold.pl"), atomically: true, encoding: .utf8)
    } catch {
      try? FileManager.default.removeItem(at: directory)
      throw error
    }
  }
}
