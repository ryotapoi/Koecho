import HaasRecognition
import Testing

@testable import KoechoPlatform

struct HaasSpeechProgressTests {
  @Test func capturedPreviewIsLeftOutOfLaterPreviewsAndTheFinal() {
    var progress = HaasSpeechProgress()
    #expect(progress.receive(.init(committed: [], open: "京都の")).preview == "京都の")
    progress.capturePreview()
    #expect(progress.receive(.init(committed: [], open: "京都の桜")).preview == "桜")
    #expect(progress.receive(.init(committed: ["京都の桜。"], open: "")) == .init(finals: ["桜。"]))
    #expect(progress.receive(.init(committed: [], open: "神戸")).preview == "神戸")
  }

  @Test func speechArrivingAfterCaptureRemainsAvailable() {
    var progress = HaasSpeechProgress()
    _ = progress.receive(.init(committed: [], open: "京都"))
    progress.capturePreview()
    _ = progress.receive(.init(committed: [], open: "京都の桜"))
    #expect(progress.preview == "の桜")
  }

  @Test func fullyCapturedPhraseDeliversNoFinal() {
    var progress = HaasSpeechProgress()
    _ = progress.receive(.init(committed: [], open: "京都"))
    progress.capturePreview()
    #expect(progress.receive(.init(committed: ["京都"], open: "")) == .init())
  }

  @Test func abandonedPhraseClearsItsPreviewWithoutHidingTheNextOne() {
    var progress = HaasSpeechProgress()
    _ = progress.receive(.init(committed: [], open: "あ"))
    #expect(progress.receive(.init(committed: [], open: "")).preview == "")
    _ = progress.receive(.init(committed: [], open: "あ"))
    progress.capturePreview()
    #expect(progress.receive(.init(committed: [], open: "京都")).preview == "京都")
  }

  @Test func questionAndExclamationMarksAreFullwidth() {
    var progress = HaasSpeechProgress()
    #expect(progress.receive(.init(committed: [], open: "分かりますか?")).preview == "分かりますか？")
    progress.capturePreview()
    #expect(
      progress.receive(.init(committed: ["分かりますか?はい!"], open: "")) == .init(finals: ["はい！"]))
  }

  @Test func severalCommittedPhrasesArriveInOrder() {
    var progress = HaasSpeechProgress()
    _ = progress.receive(.init(committed: [], open: "京"))
    #expect(
      progress.receive(.init(committed: ["京都", "神戸"], open: "奈良"))
        == .init(finals: ["京都", "神戸"], preview: "奈良"))
  }
}
