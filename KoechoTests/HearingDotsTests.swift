import AppKit
import KoechoCore
import KoechoPlatform
import KoechoTestSupport
import SwiftUI
import Testing

@testable import Koecho

@MainActor
@Suite(.failOnUnexpectedAppInput, .serialized, .timeLimit(.minutes(1)))
struct HearingDotsTests {
  private final class Clock {
    var now = ContinuousClock.now
  }

  @MainActor
  private struct Session {
    let clock = Clock()
    let appState = makeTestAppState()
    let engine = MockRestartableVoiceInputEngine()
    let textView = MockTextViewOperating()
    let coordinator: VoiceInputCoordinator

    init(text: String = "") {
      appState.settings.voiceInput.isVoiceInputEnabled = true
      appState.advanceInputPanel(.openWithHotkey(UUID()))
      appState.setInputText(text)
      coordinator = VoiceInputCoordinator(
        appState: appState, makeEngine: { [engine] in engine }, now: { [clock] in clock.now })
      textView.replaceText(text)
      coordinator.textView = textView
      coordinator.moveVoiceInsertionPoint(toEndOf: text)
      coordinator.startEngine()
      coordinator.voiceInputDidReceiveFirstSound()
    }

    func speak(seconds: Double) {
      for _ in 0..<Int((seconds * 10).rounded()) {
        coordinator.voiceInputDidHearVoice()
        clock.now += .milliseconds(100)
      }
    }
  }

  @Test(arguments: ["", "typed"])
  func voiceWithoutTextShowsDotsWhereSpeechWillGo(text: String) {
    let session = Session(text: text)
    #expect(session.textView.hearingDotsPosition == nil)
    session.coordinator.voiceInputDidHearVoice()
    #expect(session.textView.hearingDotsPosition == text.utf16.count)
  }

  @Test func previewHidesDotsUntilItIsGone() {
    let session = Session()
    session.coordinator.voiceInputDidHearVoice()
    session.coordinator.voiceInput(didUpdateVolatile: "途中")
    #expect(session.textView.hearingDotsPosition == nil)

    session.textView.volatileRange = NSRange(location: 0, length: 2)
    session.clock.now += .seconds(5)
    session.coordinator.voiceInputDidHearVoice()
    #expect(session.textView.hearingDotsPosition == nil)
  }

  @Test func dotsReturnAfterFinalTextOnlyOnceTheUsualGapHasPassed() {
    let session = Session()
    session.coordinator.voiceInput(didFinalize: "確定")
    session.clock.now += .milliseconds(300)
    session.coordinator.voiceInputDidHearVoice()
    #expect(session.textView.hearingDotsPosition == nil)

    session.clock.now += .milliseconds(300)
    session.coordinator.voiceInputDidHearVoice()
    #expect(session.textView.hearingDotsPosition == 2)
  }

  @Test func fastRecognizerShowsDotsOnlyWhenTextIsLaterThanUsual() {
    let session = Session()
    session.engine.continuedVoiceBeforeTextIsLate = .seconds(1.2)
    session.speak(seconds: 1.1)
    #expect(session.textView.hearingDotsPosition == nil)
    session.coordinator.voiceInput(didFinalize: "確定")

    session.clock.now += .milliseconds(500)
    session.speak(seconds: 1.1)
    #expect(session.textView.hearingDotsPosition == nil)
    session.speak(seconds: 0.2)
    #expect(session.textView.hearingDotsPosition == 2)
  }

  @Test func separateSoundsDoNotAddUpToLateText() {
    let session = Session()
    session.engine.continuedVoiceBeforeTextIsLate = .seconds(1.2)
    for _ in 0..<5 {
      session.coordinator.voiceInputDidHearVoice()
      session.clock.now += .seconds(1.3)
    }
    #expect(session.textView.hearingDotsPosition == nil)
  }

  @Test func voiceBeforeAnEditDoesNotCountTowardLateText() async {
    let session = Session(text: "typed")
    session.engine.continuedVoiceBeforeTextIsLate = .seconds(1.2)
    session.speak(seconds: 1.1)
    session.coordinator.handleTextChanged()
    await session.coordinator.restartTranscriberTask?.value
    session.coordinator.voiceInputDidReceiveFirstSound()
    session.speak(seconds: 0.3)
    #expect(session.textView.hearingDotsPosition == nil)
  }

  @Test func stoppingCancellingAndFailingHideDots() async {
    let endings: [@MainActor (Session) async -> Void] = [
      { await $0.coordinator.stopEngine() },
      { $0.coordinator.cancelEngine() },
      { $0.coordinator.voiceInput(didEncounterError: .recognitionEnded) },
    ]
    for end in endings {
      let session = Session()
      session.coordinator.voiceInputDidHearVoice()
      #expect(session.textView.hearingDotsPosition != nil)
      await end(session)
      #expect(session.textView.hearingDotsPosition == nil)
      session.coordinator.voiceInputDidHearVoice()
      #expect(session.textView.hearingDotsPosition == nil)
    }
  }

  @Test func restartingTheRecognizerHidesDotsUntilTheMicrophoneIsHeardAgain() async {
    let session = Session(text: "typed")
    session.coordinator.voiceInputDidHearVoice()
    session.coordinator.handleTextChanged()
    #expect(session.textView.hearingDotsPosition == nil)
    session.coordinator.voiceInputDidHearVoice()
    #expect(session.textView.hearingDotsPosition == nil)

    await session.coordinator.restartTranscriberTask?.value
    session.coordinator.voiceInputDidHearVoice()
    #expect(session.textView.hearingDotsPosition == nil)
    session.coordinator.voiceInputDidReceiveFirstSound()
    session.coordinator.voiceInputDidHearVoice()
    #expect(session.textView.hearingDotsPosition == 5)
  }

  @Test func editingAgainBeforeAnyTextArrivesHidesDots() async {
    let session = Session(text: "typed")
    session.coordinator.handleTextChanged()
    await session.coordinator.restartTranscriberTask?.value
    session.coordinator.voiceInputDidReceiveFirstSound()
    session.coordinator.voiceInputDidHearVoice()
    #expect(session.textView.hearingDotsPosition != nil)
    session.coordinator.handleTextChanged()
    #expect(session.textView.hearingDotsPosition == nil)
  }

  @Test func promptKeepsDotsOutOfTheBody() {
    let session = Session()
    session.appState.advanceInputPanel(
      .showPrompt(Script(name: "AI", scriptPath: "ai.sh", requiresPrompt: true)))
    session.coordinator.voiceInputDidHearVoice()
    #expect(session.textView.hearingDotsPosition == nil)

    session.coordinator.currentVoiceTarget = .prompt
    session.coordinator.voiceInputDidHearVoice()
    #expect(session.textView.hearingDotsPosition == nil)
    #expect(session.appState.showsPromptHearingDots)
  }

  private func makePromptSession() -> Session {
    let session = Session()
    session.appState.advanceInputPanel(
      .showPrompt(Script(name: "AI", scriptPath: "ai.sh", requiresPrompt: true)))
    session.coordinator.currentVoiceTarget = .prompt
    return session
  }

  @Test func promptShowsDotsOnlyWhileItWaitsForText() {
    let session = makePromptSession()
    #expect(!session.appState.showsPromptHearingDots)
    session.coordinator.voiceInputDidHearVoice()
    #expect(session.appState.showsPromptHearingDots)

    session.coordinator.voiceInput(didUpdateVolatile: "途中")
    #expect(!session.appState.showsPromptHearingDots)
    session.clock.now += .seconds(5)
    session.coordinator.voiceInputDidHearVoice()
    #expect(!session.appState.showsPromptHearingDots)

    session.coordinator.voiceInput(didFinalize: "確定")
    session.clock.now += .milliseconds(600)
    session.coordinator.voiceInputDidHearVoice()
    #expect(session.appState.showsPromptHearingDots)
  }

  @Test func promptWaitsAsLongAsTheBodyWithAFastRecognizer() {
    let session = makePromptSession()
    session.engine.continuedVoiceBeforeTextIsLate = .seconds(1.2)
    session.speak(seconds: 1.1)
    #expect(!session.appState.showsPromptHearingDots)
    session.speak(seconds: 0.2)
    #expect(session.appState.showsPromptHearingDots)
  }

  @Test func closingThePromptOrStoppingHidesItsDots() async {
    let endings: [@MainActor (Session) async -> Void] = [
      { session in
        session.appState.advanceInputPanel(.closePrompt)
        session.coordinator.didClosePrompt()
      },
      { await $0.coordinator.stopEngine() },
      { $0.coordinator.cancelEngine() },
      { $0.coordinator.voiceInput(didEncounterError: .recognitionEnded) },
    ]
    for end in endings {
      let session = makePromptSession()
      session.coordinator.voiceInputDidHearVoice()
      #expect(session.appState.showsPromptHearingDots)
      await end(session)
      #expect(!session.appState.showsPromptHearingDots)
      #expect(session.textView.hearingDotsPosition == nil)
    }
  }

  @Test func promptDotsDisappearAfterVoiceEndsWithoutText() async throws {
    let session = makePromptSession()
    session.coordinator.voiceInputDidHearVoice()
    try await Task.sleep(for: .milliseconds(700))
    #expect(session.appState.showsPromptHearingDots)
    while session.appState.showsPromptHearingDots { try await Task.sleep(for: .milliseconds(50)) }
  }

  private func rendering(of view: NSView) throws -> Data {
    let image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: image)
    return try #require(image.tiffRepresentation)
  }

  @Test func placeholderGivesWayToDotsAndReturnsOnlyIfTheTextIsStillEmpty() throws {
    let (window, textView) = makeEditor("")
    defer { window.close() }
    let empty = try rendering(of: textView)
    textView.placeholder = "Listening"
    let listening = try rendering(of: textView)
    #expect(listening != empty)

    textView.showHearingDots(at: 0)
    let dots = try #require(textView.subviews.first { $0 is HearingDotsView })
    dots.isHidden = true
    #expect(try rendering(of: textView) == empty)
    #expect(textView.accessibilityPlaceholderValue() == "Listening")

    textView.hideHearingDots()
    #expect(try rendering(of: textView) == listening)

    textView.showHearingDots(at: 0)
    textView.setVolatileText("Text", at: 0)
    let withText = try rendering(of: textView)
    textView.placeholder = nil
    #expect(try rendering(of: textView) == withText)
  }

  private struct PromptHost: View {
    let showsDots: Bool
    @State private var text = ""
    @FocusState private var isFocused: Bool

    var body: some View {
      PromptInputView(
        promptText: text, volatilePromptText: "", showsHearingDots: showsDots,
        promptScript: Script(name: "AI", scriptPath: "ai.sh", requiresPrompt: true),
        panelActions: InputPanelState.closed.availableActions(), onExecuteScript: {}, onCancelPrompt: {},
        onPromptEdited: { text = $0 }, isFocused: $isFocused)
    }
  }

  private func promptField(in view: NSView) -> NSTextField? {
    if let field = view as? NSTextField, field.isEditable { return field }
    return view.subviews.lazy.compactMap { self.promptField(in: $0) }.first
  }

  @Test func promptPlaceholderTurnsInvisibleWhileDotsShowWithoutMovingTheField() throws {
    let host = NSHostingView(rootView: PromptHost(showsDots: false))
    host.frame = NSRect(x: 0, y: 0, width: 320, height: 120)
    let window = TestWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer { window.close() }
    host.layoutSubtreeIfNeeded()
    let field = try #require(promptField(in: host))
    let title = String(localized: "Prompt")
    func placeholderAlpha() -> CGFloat? {
      guard let text = field.placeholderAttributedString, text.length > 0 else { return nil }
      return (text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor)?.alphaComponent
    }
    func placeholderText() -> String? { field.placeholderAttributedString?.string ?? field.placeholderString }
    let frame = field.convert(field.bounds, to: host)
    #expect(placeholderText() == title)
    #expect(placeholderAlpha() != 0)

    for showsDots in [true, false] {
      host.rootView = PromptHost(showsDots: showsDots)
      host.layoutSubtreeIfNeeded()
      #expect(placeholderText() == title)
      #expect((placeholderAlpha() == 0) == showsDots)
      #expect(field.convert(field.bounds, to: host) == frame)
    }

    #expect(window.makeFirstResponder(field))
    let editor = try #require(field.currentEditor() as? NSTextView)
    editor.setMarkedText(
      "へんかん", selectedRange: NSRange(location: 4, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    for showsDots in [true, false] {
      host.rootView = PromptHost(showsDots: showsDots)
      host.layoutSubtreeIfNeeded()
      #expect(editor.string == "へんかん")
      #expect(editor.markedRange() == NSRange(location: 0, length: 4))
    }
  }

  private func makeEditor(_ text: String, height: CGFloat = 120) -> (TestWindow, VoiceInputTextView) {
    let window = TestWindow(
      contentRect: NSRect(x: 0, y: 0, width: 220, height: height), styleMask: .borderless, backing: .buffered,
      defer: false)
    window.isReleasedWhenClosed = false
    let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 220, height: height))
    let textView = VoiceInputTextView(frame: scrollView.bounds)
    textView.font = .systemFont(ofSize: NSFont.systemFontSize)
    textView.textContainerInset = NSSize(width: 5, height: 8)
    textView.allowsUndo = true
    textView.isVerticallyResizable = true
    textView.isHorizontallyResizable = false
    scrollView.documentView = textView
    window.contentView = scrollView
    textView.replaceText(text)
    scrollView.layoutSubtreeIfNeeded()
    return (window, textView)
  }

  private func caret(_ position: Int, in textView: VoiceInputTextView, _ window: NSWindow) -> NSRect {
    let screen = textView.firstRect(forCharacterRange: NSRange(location: position, length: 0), actualRange: nil)
    return textView.convert(window.convertFromScreen(screen), from: nil)
  }

  @Test(arguments: [("", 0), ("短い文", 3), ("文の途中に入れる", 3), ("一行目\n二行目\n三行目", 2)])
  func dotsStartAtTheCaretAndTouchTheBottomOfItsLine(text: String, position: Int) {
    let (window, textView) = makeEditor(text)
    defer { window.close() }
    textView.showHearingDots(at: position)
    let caret = caret(position, in: textView, window)
    #expect(textView.isShowingHearingDots)
    #expect(abs(textView.hearingDotsFrame.minX - caret.minX) < 0.5)
    #expect(textView.hearingDotsFrame.minY < caret.maxY)
    #expect(textView.hearingDotsFrame.minY > caret.midY)
  }

  @Test(arguments: [13, 17, 26])
  func dotsAreAboutAsWideAsOneFullWidthCharacter(fontSize: CGFloat) {
    let (window, textView) = makeEditor("")
    defer { window.close() }
    textView.font = .systemFont(ofSize: fontSize)
    textView.showHearingDots(at: 0)
    #expect((fontSize * 0.9...fontSize * 1.1).contains(textView.hearingDotsFrame.width))
  }

  @Test func dotsStayVisibleAtTheRightEdgeAndMoveAboveWhenThereIsNoRoomBelow() {
    let (window, textView) = makeEditor("一行目\n二行目\n三行目\n四行目", height: 32)
    defer { window.close() }
    textView.scroll(.zero)
    textView.showHearingDots(at: 5)
    #expect(textView.hearingDotsFrame.midY < caret(5, in: textView, window).midY)
    #expect(textView.visibleRect.contains(textView.hearingDotsFrame))

    let (wideWindow, wide) = makeEditor(String(repeating: "あ", count: 15))
    defer { wideWindow.close() }
    wide.showHearingDots(at: 15)
    #expect(wide.visibleRect.contains(wide.hearingDotsFrame))
  }

  @Test func dotsLeaveTextSelectionUndoAndCompositionUntouched() {
    let (window, textView) = makeEditor("本文の選択")
    defer { window.close() }
    textView.setSelectedRange(NSRange(location: 1, length: 2))
    var changes = 0
    textView.onTextChanged = { _ in changes += 1 }
    textView.showHearingDots(at: 1)
    textView.hideHearingDots()
    #expect(textView.string == "本文の選択")
    #expect(textView.selectedRange() == NSRange(location: 1, length: 2))
    #expect(textView.undoManager?.canUndo != true)

    textView.setMarkedText(
      "へんかん", selectedRange: NSRange(location: 4, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    let marked = textView.markedRange()
    let changesBeforeDots = changes
    textView.showHearingDots(at: 1)
    #expect(textView.isShowingHearingDots)
    #expect(textView.markedRange() == marked)
    #expect(changes == changesBeforeDots)
    let caret = caret(NSMaxRange(marked), in: textView, window)
    #expect(abs(textView.hearingDotsFrame.minX - caret.minX) < 0.5)
    #expect(textView.hearingDotsFrame.minY > caret.midY)
  }

  @Test func previewAndLockingTheEditorHideDots() {
    let (window, textView) = makeEditor("")
    defer { window.close() }
    textView.showHearingDots(at: 0)
    textView.setVolatileText("途中", at: 0)
    #expect(!textView.isShowingHearingDots)
    textView.showHearingDots(at: 0)
    #expect(!textView.isShowingHearingDots)

    textView.clearVolatileText()
    textView.showHearingDots(at: 0)
    #expect(textView.isShowingHearingDots)
    textView.isEditable = false
    #expect(!textView.isShowingHearingDots)
  }

  @Test func dotsDisappearAfterVoiceEndsWithoutText() async throws {
    let (window, textView) = makeEditor("")
    defer { window.close() }
    textView.showHearingDots(at: 0)
    try await Task.sleep(for: .milliseconds(700))
    #expect(textView.isShowingHearingDots)
    while textView.isShowingHearingDots { try await Task.sleep(for: .milliseconds(50)) }
  }
}
