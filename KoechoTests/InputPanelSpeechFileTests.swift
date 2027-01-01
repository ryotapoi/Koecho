import AppKit
import Foundation
import KoechoCore
import KoechoTestSupport
import Testing

@testable import Koecho
@testable import KoechoPlatform

@MainActor
@Suite(.failOnUnexpectedAppInput, .serialized)
struct InputPanelSpeechFileTests {
  @Test func confirmPastesUnfinalizedSpeechInPlaceAndRestoresClipboard() async throws {
    let fixture = SpeechAudioFixture.sightseeing
    let input = try OfflineSpeechInput(fixture.fileURL())
    let engine = makeEngine(input: input)
    let original = "original clipboard"
    let clipboard = ClipboardPasteTestSupport(original: original)
    let ctx = makeController(paster: clipboard.paster, foreground: clipboard.foreground, makeEngine: { engine })
    ctx.appState.settings.script.autoRunScriptId = nil
    ctx.appState.settings.paste.pasteDelay = 0.1
    defer { engine.cancel() }

    let view = try await openEditor(ctx, input: input, engine: engine, body: "before||after")
    try await input.play(trailingSilenceSeconds: 0.25)
    let previewArrived = try await waitForCondition {
      fixture.occursOnceInOrder(in: view.string) || engine.state != .listening
    }
    try #require(previewArrived && engine.state == .listening)
    try #require(view.volatileRange != nil)
    let lastWord = try #require(fixture.words.last)
    try #require(!view.finalizedString.contains(lastWord))

    let confirmation = try #require(ctx.controller.confirm())
    await confirmation.value
    let restored = try await waitForCondition(timeout: .seconds(2)) { clipboard.pasteboard.text == original }
    #expect(restored)
    try #require(clipboard.deliveries.count == 1)
    let delivery = try #require(clipboard.deliveries.first)
    #expect(delivery.applicationPID == clipboard.foreground.applicationA.processIdentifier)
    let pasted = try #require(delivery.text)
    let parts = pasted.components(separatedBy: "|")
    try #require(parts.count == 3)
    #expect(parts[0] == "before")
    #expect(fixture.occursOnceInOrder(in: parts[1]))
    #expect(parts[2] == "after")
    #expect(ctx.appState.errorMessage == nil)
  }

  @Test func cursorMoveRestartsRecognitionAndKeepsBothUtterancesAtTheirCarets() async throws {
    let first = SpeechAudioFixture.sightseeing
    let second = SpeechAudioFixture.trainTrip
    let input = try OfflineSpeechInput(first.fileURL())
    let nextFile = try second.fileURL()
    let engine = makeEngine(input: input)
    let ctx = makeController(makeEngine: { engine })
    defer { engine.cancel() }

    let view = try await openEditor(ctx, input: input, engine: engine, body: "before||between||after")
    try await input.play()
    let firstArrived = try await waitForCondition {
      first.occursOnceInOrder(in: view.string) || engine.state != .listening
    }
    try #require(firstArrived && engine.state == .listening)
    let nextCaret = try #require(view.string.range(of: "|after"))
    let location = nextCaret.lowerBound.utf16Offset(in: view.string)
    let previousSession = engine.recognitionSessionID
    try input.prepare(nextFile)

    view.setSelectedRanges([NSValue(range: NSRange(location: location, length: 0))],
                           affinity: .downstream, stillSelecting: false)
    let restarted = try await waitForCondition {
      (input.isRunning && engine.recognitionSessionID != previousSession) || engine.state != .listening
    }
    try #require(restarted && input.isRunning && engine.state == .listening)
    try await input.play()
    let secondArrived = try await waitForCondition {
      second.occursOnceInOrder(in: view.string) || engine.state != .listening
    }
    try #require(secondArrived && engine.state == .listening)
    let confirmation = try #require(ctx.controller.confirm())
    await confirmation.value

    let pasted = try #require(ctx.paster.pastedTexts.first)
    #expect(ctx.paster.pastedTexts.count == 1)
    let parts = pasted.components(separatedBy: "|")
    try #require(parts.count == 5)
    #expect(parts[0] == "before")
    #expect(first.occursOnceInOrder(in: parts[1]))
    #expect(parts[2] == "between")
    #expect(second.occursOnceInOrder(in: parts[3]))
    #expect(parts[4] == "after")
    for word in first.words { #expect(!parts[3].contains(word)) }
    for word in second.words { #expect(!parts[1].contains(word)) }
    #expect(ctx.appState.errorMessage == nil)
  }

  private func makeEngine(input: OfflineSpeechInput) -> SpeechAnalyzerEngine {
    SpeechAnalyzerEngine(
      locale: Locale(identifier: "ja-JP"), deviceUID: nil,
      verificationCache: SpeechModelVerificationCache(), audioInputExclusiveAccess: AudioInputExclusiveAccess(),
      dependencies: .init(
        permissionAction: { .proceed },
        audioInput: { _ in .init(microphone: input, notice: nil) }))
  }

  private func openEditor<PasteDriver: Pasting>(
    _ ctx: ControllerTestContext<PasteDriver>, input: OfflineSpeechInput, engine: SpeechAnalyzerEngine, body: String
  ) async throws -> VoiceInputTextView {
    ctx.controller.showPanel()
    let view = try #require(findVoiceInputTextView(in: ctx.controller))
    view.insertText(body, replacementRange: NSRange(location: 0, length: 0))
    view.setSelectedRanges([NSValue(range: NSRange(location: "before|".utf16.count, length: 0))],
                           affinity: .downstream, stillSelecting: false)
    let ready = try await waitForCondition {
      (input.isRunning && engine.startTask == nil) || engine.state != .listening
    }
    try #require(ready && input.isRunning && engine.state == .listening)
    return view
  }
}

extension OfflineSpeechInput: @retroactive SpeechMicrophoneCapturing {}
