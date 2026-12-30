import AppKit
import Foundation
import KoechoCore
import KoechoTestSupport
import Testing

@testable import Koecho
@testable import KoechoPlatform

private let haasIsInstalled = FileManager.default.fileExists(
  atPath: URL.applicationSupportDirectory.appending(path: "Koecho-Haas/Haas-ja-v1.5-fp16").path)

@MainActor
@Suite(.serialized, .timeLimit(.minutes(2)))
struct InputPanelHaasFileTests {
  @Test(.enabled(if: haasIsInstalled))
  func typingWhileSpeakingKeepsEveryWordOnce() async throws {
    let fixture = SpeechAudioFixture.sightseeing
    let input = try OfflineSpeechInput(fixture.fileURL())
    let engine = HaasVoiceInputEngine(
      deviceUID: nil, audioInputExclusiveAccess: AudioInputExclusiveAccess(),
      dependencies: .init(
        permissionAction: { .proceed },
        audioInput: { engine, _ in .init(format: try input.configure(engine), notice: nil) }))
    let ctx = makeController(makeEngine: { engine })
    ctx.appState.settings.script.autoRunScriptId = nil
    defer { engine.cancel() }
    ctx.controller.showPanel()
    let view = try #require(findVoiceInputTextView(in: ctx.controller))
    await engine.startTask?.value
    try #require(input.isRunning && engine.state == .listening)

    let playback = Task { try await input.play() }
    for keys in 1...3 {
      let length = view.string.count
      let spoke = try await waitForCondition(timeout: .seconds(60)) {
        (view.volatileRange != nil && view.string.count > length) || engine.state != .listening
      }
      try #require(spoke && engine.state == .listening)
      view.insertText("*", replacementRange: NSRange(location: NSNotFound, length: 0))
      #expect(view.string.count { $0 == "*" } == keys)
    }
    let resumed = try await waitForCondition { view.volatileRange != nil || engine.state != .listening }
    try #require(resumed && engine.state == .listening)
    try await playback.value
    let confirmation = try #require(ctx.controller.confirm())
    await confirmation.value

    let pasted = try #require(ctx.paster.pastedTexts.first)
    #expect(pasted.count { $0 == "*" } == 3)
    #expect(!pasted.hasSuffix("*"))
    #expect(fixture.occursOnceInOrder(in: pasted.replacing("*", with: "")), "\(pasted)")
    #expect(ctx.appState.errorMessage == nil)
  }
}
