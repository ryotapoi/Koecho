import KoechoCore
import SwiftUI

struct AutoRunScriptMenuContent: View {
  let scriptSettings: ScriptSettings
  var isProcessingConfirmation: () -> Bool = { false }

  var body: some View {
    Toggle(isOn: selection(for: nil)) {
      AutoRunScriptLabel(script: nil)
    }
    Divider()
    ForEach(scriptSettings.eligibleAutoRunScripts) { script in
      Toggle(isOn: selection(for: script.id)) {
        AutoRunScriptLabel(script: script)
      }
    }
  }

  func selection(for id: UUID?) -> Binding<Bool> {
    Binding(
      get: { scriptSettings.autoRunScriptId == id },
      set: { _ in
        guard !isProcessingConfirmation() else { return }
        scriptSettings.autoRunScriptId = id
      }
    )
  }
}

// MARK: - Previews

#Preview("With Scripts") {
  let defaults = UserDefaults(suiteName: "preview-autoRun-withScripts")!
  let settings = ScriptSettings(defaults: defaults)
  var both = Script(name: "Format", scriptPath: "format.sh")
  both.display = .init(name: "Format", symbolName: "text.alignleft")
  var symbolOnly = Script(name: "Symbol only", scriptPath: "symbol.sh")
  symbolOnly.display = .init(name: "", symbolName: "star")
  var titleOnly = Script(name: "Title only", scriptPath: "title.sh")
  titleOnly.display = .init(name: "Title only", symbolName: "")
  settings.scripts = [both, symbolOnly, titleOnly]
  return Menu("Auto-run" as String) {
    AutoRunScriptMenuContent(scriptSettings: settings)
  }
  .frame(width: 200, height: 100)
}
