func scenes() {
  Settings { SettingsView() }
  SwiftUI.Settings(content: { SettingsView() })
  SwiftUI.Settings.init { SettingsView() }
  SwiftUI.Settings<EmptyView> { EmptyView() }
  SwiftUI.Settings<EmptyView>.init(content: { EmptyView() })
  Settings(defaults: defaults)
  KoechoCore.Settings(defaults: defaults)
  AppSettings { SettingsView() }
  let note = "Settings { SettingsView() }"
}
