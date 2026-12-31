import AppKit
import Foundation
import KoechoCore
import KoechoPlatform
import KoechoTestSupport

@testable import Koecho

@MainActor
func makeTestAppState() -> AppState {
  let defaults = TemporaryDefaultsSuite().open()
  return AppState(settings: Settings(defaults: defaults))
}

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
    id: id, script: script, speechTarget: .textEditor))
  state.advanceInputPanel(.finishManualStop(
    id, input: state.inputText, context: ScriptRunnerContext(prompt: "")))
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
  state.advanceInputPanel(.collect(id, state.inputText))
  state.advanceInputPanel(.finishAuto(id, output: nil))
}
