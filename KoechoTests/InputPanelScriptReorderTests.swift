import Foundation
import KoechoCore
import Testing

@testable import Koecho

@MainActor
@Suite(.failOnUnexpectedAppInput)
struct InputPanelScriptReorderTests {
  private func makeSettings(defaults: UserDefaults) -> ScriptSettings {
    let settings = ScriptSettings(defaults: defaults)
    settings.scripts = [
      Script(name: "A", scriptPath: "/bin/a"),
      Script(name: "B", scriptPath: "/bin/b"),
      Script(name: "C", scriptPath: "/bin/c"),
      Script(name: "D", scriptPath: "/bin/d"),
    ]
    return settings
  }

  private func names(_ scripts: [Script]) -> [String] {
    scripts.map(\.name)
  }

  @Test func movesFirstItemBeforeMiddleItem() throws {
    let suite = "test-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = makeSettings(defaults: defaults)
    let scripts = settings.scripts

    settings.moveScripts(
      ids: [scripts[0].id],
      before: scripts[2].id
    )

    #expect(names(settings.scripts) == ["B", "A", "C", "D"])
  }

  @Test func movesMiddleItemBeforeFirstItem() throws {
    let suite = "test-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = makeSettings(defaults: defaults)
    let scripts = settings.scripts

    settings.moveScripts(
      ids: [scripts[2].id],
      before: scripts[0].id
    )

    #expect(names(settings.scripts) == ["C", "A", "B", "D"])
  }

  @Test func movesItemToEnd() throws {
    let suite = "test-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = makeSettings(defaults: defaults)
    let scripts = settings.scripts

    settings.moveScripts(
      ids: [scripts[0].id],
      before: nil
    )

    #expect(names(settings.scripts) == ["B", "C", "D", "A"])
  }

  @Test func preservesCurrentOrderForMultipleSources() throws {
    let suite = "test-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = makeSettings(defaults: defaults)
    let scripts = settings.scripts

    settings.moveScripts(
      ids: [scripts[2].id, UUID(), scripts[0].id],
      before: nil
    )

    #expect(names(settings.scripts) == ["B", "D", "A", "C"])
  }

  @Test func missingDestinationAppendsMovedScripts() throws {
    let suite = "test-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = makeSettings(defaults: defaults)
    let scripts = settings.scripts

    settings.moveScripts(
      ids: [scripts[1].id],
      before: UUID()
    )

    #expect(names(settings.scripts) == ["A", "C", "D", "B"])
  }

  @Test func emptySourcesLeaveScriptsUnchanged() throws {
    let suite = "test-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = makeSettings(defaults: defaults)
    let scripts = settings.scripts

    settings.moveScripts(
      ids: [],
      before: nil
    )

    #expect(settings.scripts == scripts)

    settings.moveScripts(ids: [UUID()], before: scripts[1].id)

    #expect(settings.scripts == scripts)
  }

  @Test func destinationAmongSourcesAppendsMovedScripts() throws {
    let suite = "test-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = makeSettings(defaults: defaults)
    let scripts = settings.scripts

    settings.moveScripts(ids: [scripts[1].id], before: scripts[1].id)

    #expect(names(settings.scripts) == ["A", "C", "D", "B"])
  }

  @Test func reorderedScriptsPersistThroughSettingsReloadAndKeepBuiltinNormalization() throws {
    let suite = "test-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = ScriptSettings(defaults: defaults)
    let builtin = Script.defaultBuiltins[0]
    let duplicateBuiltin = Script.defaultBuiltins[0]
    let custom = Script(name: "Custom", scriptPath: "/bin/custom")

    settings.scripts = [builtin, duplicateBuiltin, custom]
    settings.moveScripts(ids: [custom.id], before: builtin.id)

    let reloaded = ScriptSettings(defaults: defaults)
    #expect(names(reloaded.scripts) == ["Custom", "Decrease Indent"])
    #expect(reloaded.scripts.map(\.id) == [custom.id, builtin.id])
  }
}
