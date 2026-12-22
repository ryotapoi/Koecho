import Foundation
import KoechoCore
import KoechoTestSupport
import Testing

@testable import KoechoPlatform

@MainActor
struct AppStateTests {
  @Test func lastContentRetainsNonblankTextForTheCurrentInstance() {
    let defaults = TemporaryDefaultsSuite().open()
    let state = AppState(settings: Settings(defaults: defaults))
    #expect(state.lastContent == nil)
    state.retainLastContent("  recovered\n")
    for empty in ["", " \n\t"] { state.retainLastContent(empty) }
    state.setInputText("editing")
    state.offerScriptUndo(restoring: "before")
    state.settings.history.isHistoryEnabled = false
    #expect(state.lastContent == "  recovered\n")
    state.retainLastContent("next")
    #expect(state.lastContent == "next")
    #expect(AppState(settings: state.settings).lastContent == nil)
  }

  @Test func scriptUndoIsSingleUseAndInvalidatedOnlyByChangedText() {
    let defaults = TemporaryDefaultsSuite().open()
    let appState = AppState(settings: Settings(defaults: defaults))
    appState.setInputText("before")
    appState.setInputText("after")
    appState.offerScriptUndo(restoring: "before")

    appState.setInputText("after")
    #expect(appState.scriptUndoText == "before")
    #expect(appState.consumeScriptUndo() == "before")
    #expect(appState.inputText == "before")
    #expect(appState.consumeScriptUndo() == nil)

    appState.offerScriptUndo(restoring: "before")
    appState.setInputText("edited")
    #expect(appState.scriptUndoText == nil)
  }
}
