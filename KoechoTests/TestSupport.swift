import AppKit
import Foundation
import KoechoCore
import KoechoPlatform

@testable import Koecho

/// Creates an AppState backed by an isolated UserDefaults suite so tests
/// never read or write the real app preferences.
@MainActor
func makeTestAppState() -> AppState {
  let defaults = UserDefaults(suiteName: "test-\(UUID().uuidString)")!
  return AppState(settings: Settings(defaults: defaults))
}

/// Creates a VoiceInputCoordinator with an injectable engine factory,
/// using a mock engine by default.
@MainActor
func makeTestVoiceCoordinator(
  appState: AppState,
  makeEngine: @escaping () -> any VoiceInputEngine = { MockVoiceInputEngine() }
) -> VoiceInputCoordinator {
  return VoiceInputCoordinator(
    appState: appState,
    makeEngine: makeEngine
  )
}

/// Writes an executable shell script to a temporary path and returns the path.
/// Callers are responsible for removing the file if they care about cleanup.
func makeScript(_ content: String) throws -> String {
  let dir = FileManager.default.temporaryDirectory
  let path = dir.appendingPathComponent("koecho-test-\(UUID().uuidString).sh").path
  try ("#!/bin/sh\n" + content).write(toFile: path, atomically: true, encoding: .utf8)
  try FileManager.default.setAttributes(
    [.posixPermissions: 0o755],
    ofItemAtPath: path
  )
  return path
}

@MainActor
@discardableResult
func beginTestManualScript(
  in state: AppState, script: Script = Script(name: "Test", scriptPath: "cat")
) -> UUID {
  let id = UUID()
  state.advanceInputPanel(.startManual(
    id: id, script: script, input: state.inputText, context: ScriptRunnerContext(prompt: "")))
  state.advanceInputPanel(.finishManualStop(id))
  return id
}

@MainActor
@discardableResult
func beginTestConfirmation(in state: AppState) -> UUID {
  let id = UUID()
  state.advanceInputPanel(.confirm(
    id: id, target: .current, script: Script(name: "Test", scriptPath: "cat"), speechTarget: .textEditor))
  return id
}

@MainActor
func failTestConfirmation(_ id: UUID, in state: AppState) {
  state.advanceInputPanel(.finishConfirmStop(id))
  state.advanceInputPanel(.collect(id, .prepared(state.inputText)))
  state.advanceInputPanel(.finishAuto(id, output: nil))
}
