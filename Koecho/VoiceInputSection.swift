import KoechoCore
import KoechoPlatform
import Speech
import SwiftUI

struct VoiceInputSection: View {
  let appState: AppState
  private var voiceInput: VoiceInputSettings { appState.settings.voiceInput }
  let onChangeRecognition: @MainActor (InputPanelState.RecognitionChange) async -> Void
  let languages: InputPanelLanguages

  var voiceInputEnabled: Binding<Bool> {
    Binding(
      get: { voiceInput.isVoiceInputEnabled },
      set: { changeRecognition(.enabled($0)) }
    )
  }

  var speechAnalyzerLocale: Binding<String> {
    Binding(
      get: { voiceInput.speechAnalyzerLocale },
      set: { changeRecognition(.language($0)) }
    )
  }

  var languageSection: SpeechAnalyzerLanguageSection {
    SpeechAnalyzerLanguageSection(
      selection: speechAnalyzerLocale,
      voiceInput: voiceInput,
      isSelectionDisabled: !appState.inputPanel.canChangeRecognition,
      languages: languages
    )
  }

  var body: some View {
    @Bindable var voiceInput = voiceInput
    Section("Voice Input") {
      Toggle("Enable voice input", isOn: voiceInputEnabled)
        .disabled(!appState.inputPanel.canChangeRecognition)
      languageSection
    }
    Section("Microphone Settings") {
      AudioInputDeviceSection(
        deviceUID: $voiceInput.audioInputDeviceUID,
        deviceName: $voiceInput.audioInputDeviceName
      )
    }
  }

  private func changeRecognition(_ change: InputPanelState.RecognitionChange) {
    Task.immediate { @MainActor in
      await onChangeRecognition(change)
    }
  }
}

struct SpeechAnalyzerLanguageSection: View {
  @Binding var selection: String
  let voiceInput: VoiceInputSettings
  let isSelectionDisabled: Bool
  let languages: InputPanelLanguages

  private var manager: SpeechAnalyzerLocaleManager { languages.manager }
  @State private var isManageSheetPresented = false

  var pickerLocales: [LocaleItem] { manager.isLoading ? [] : manager.reservedLocales }

  var pickerSelection: Binding<String> {
    speechAnalyzerPickerSelection($selection, locales: pickerLocales)
  }

  func loadLanguages() async {
    await updateSpeechAnalyzerSelection(selection: $selection) { currentSelection in
      await manager.loadLocales(currentSelection: currentSelection)
    }
  }

  func prepareSelection() async {
    guard !manager.isLoading else { return }
    await manager.downloadAsset(for: selection, currentSelection: selection)
  }

  var body: some View {
    Group {
      if manager.isLoading {
        ProgressView("Loading languages…")
          .controlSize(.small)
      } else {
        VStack(alignment: .leading, spacing: 4) {
          let reservedLocales = pickerLocales
          if reservedLocales.isEmpty {
            Text("No languages downloaded")
              .foregroundStyle(.secondary)
          } else {
            Picker(
              "Language",
              selection: pickerSelection
            ) {
              ForEach(reservedLocales) { locale in
                Text(locale.displayLabel).tag(locale.identifier)
              }
            }
            .disabled(isSelectionDisabled)
          }

          if manager.isDownloading {
            HStack(spacing: 6) {
              ProgressView().controlSize(.small)
              Text("Downloading model…")
                .font(.caption).foregroundStyle(.secondary)
            }
          } else if let detail = manager.downloadErrorDetail {
            speechModelDownloadError(detail)
          }
        }

        HStack {
          Spacer()
          Button("Manage Languages…") { isManageSheetPresented = true }
            .buttonStyle(.bordered)
        }
      }
    }
    .task { await loadLanguages() }
    .task(id: selection) { await prepareSelection() }
    .sheet(
      isPresented: $isManageSheetPresented,
      onDismiss: {
        Task {
          await updateSpeechAnalyzerSelection(selection: $selection) { currentSelection in
            await manager.refreshReservedList(currentSelection: currentSelection)
          }
        }
      }
    ) {
      @Bindable var voiceInput = voiceInput
      LanguageManagementSheet(
        selection: $selection,
        haasLookahead: $voiceInput.haasLookahead,
        languages: languages
      )
    }
  }
}

private func speechModelDownloadError(_ detail: String) -> some View {
  Text(.downloadFailed(detail))
    .font(.caption).foregroundStyle(.red)
}

@MainActor
func speechAnalyzerPickerSelection(
  _ selection: Binding<String>, locales: [LocaleItem]
) -> Binding<String> {
  Binding(
    get: {
      let identifier = selection.wrappedValue
      guard !locales.contains(where: { $0.identifier == identifier }) else { return identifier }
      let key = SpeechLocale.normalizationKey(identifier)
      return locales.first(where: { $0.normalizedKey == key })?.identifier ?? identifier
    },
    set: { selection.wrappedValue = $0 }
  )
}

@MainActor
func updateSpeechAnalyzerSelection(
  selection: Binding<String>,
  reload: @MainActor (String) async -> String?
) async {
  let requestedSelection = selection.wrappedValue
  let corrected = await reload(requestedSelection)
  guard !Task.isCancelled, selection.wrappedValue == requestedSelection,
    let corrected
  else { return }
  selection.wrappedValue = corrected
}

struct LanguageManagementSheet: View {
  enum Category: Hashable {
    case apple, other
  }

  private enum LanguageOperation: Equatable {
    case downloading
    case releasing
    case downloadFailed(String)
    case releaseFailed
  }

  @Binding var selection: String
  @Binding var haasLookahead: HaasLookahead
  let languages: InputPanelLanguages
  private var manager: SpeechAnalyzerLocaleManager { languages.manager }

  @Environment(\.dismiss) private var dismiss
  @State private var operations: [String: LanguageOperation] = [:]
  @State private var category: Category
  @State private var showsLicense = false
  @State private var haasDeleteError: String?
  @State private var haasDeleteOwner = AsyncOperationOwner()
  private let preview: PreviewContent?

  struct PreviewContent {
    let appleLocales: [LocaleItem]
    let haasState: SpeechModelStatus
    var showsSecondModel = false
  }

  init(
    selection: Binding<String>, haasLookahead: Binding<HaasLookahead>, languages: InputPanelLanguages,
    category: Category = .apple, preview: PreviewContent? = nil
  ) {
    _selection = selection
    _haasLookahead = haasLookahead
    self.languages = languages
    _category = State(initialValue: category)
    self.preview = preview
  }

  var body: some View {
    NavigationStack {
      VStack(spacing: 0) {
        Picker("Language Source", selection: $category) {
          Text("Apple Standard").tag(Category.apple)
          Text("Other").tag(Category.other)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .padding()
        switch category {
        case .apple: appleLanguages
        case .other: otherLanguages
        }
      }
      .navigationTitle("Manage Languages")
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") { dismiss() }
        }
      }
    }
    .frame(minWidth: 420, minHeight: 300)
    .sheet(isPresented: $showsLicense) {
      VStack(alignment: .leading, spacing: 12) {
        Text("Haas license").font(.headline)
        Text("HaasCoreML and Haas-ja-v1.5-CoreML are licensed under Apache 2.0.")
        Link("Model distribution", destination: URL(string: "https://huggingface.co/third-intelligence/Haas-ja-v1.5-CoreML")!)
        ScrollView {
          Text(verbatim: HaasModelInstallation.license)
            .font(.system(.caption, design: .monospaced))
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        Button("Done") { showsLicense = false }
          .frame(maxWidth: .infinity, alignment: .trailing)
      }
      .padding()
      .frame(width: 560, height: 440)
    }
  }

  private var appleLanguages: some View {
    List {
      ForEach(preview?.appleLocales ?? manager.allLocales) { item in
        let operation = operations[item.normalizedKey]
        VStack(alignment: .leading) {
          SpeechModelRow(name: item.displayName) {
            Text(item.identifier).foregroundStyle(.secondary)
          } controls: {
            if case .downloading = operation {
              ProgressView().controlSize(.small)
            } else if item.isReserved || operation == .releasing {
              Button("Release") {
                Task { await releaseLocale(item) }
              }
              .buttonStyle(.bordered)
              .disabled(operation == .releasing)
            } else {
              Button("Download") {
                Task { await downloadLocale(item) }
              }
              .buttonStyle(.borderedProminent)
            }
          }
          if case .downloadFailed(let detail) = operation {
            speechModelDownloadError(detail)
          } else if case .releaseFailed = operation {
            Text("Could not release the language.")
              .font(.caption).foregroundStyle(.red)
          }
        }
      }
    }
  }

  private var otherLanguages: some View {
    List {
      OtherSpeechModelRow(
        name: SpeechAnalyzerLocaleManager.haasJapanese.displayName,
        size: Text("About 0.7 GB"),
        status: preview?.haasState ?? haasStatus,
        showLicense: { showsLicense = true },
        download: { Task { await installHaas() } },
        delete: { Task { await removeHaas() } }
      ) {
        HaasOptionsButton(selection: $haasLookahead)
      }
      if preview?.showsSecondModel == true {
        OtherSpeechModelRow(
          name: String(localized: "Example Model"), size: Text(verbatim: "320 MB"), status: .available,
          showLicense: {}, download: {}, delete: {}
        ) { EmptyView() }
      }
    }
  }

  private var haasStatus: SpeechModelStatus {
    switch manager.haas.state {
    case .available: .available
    case .downloading(let progress): .downloading(progress)
    case .preparing: .preparing
    case .installed: .installed(deleteError: haasDeleteError)
    case .failed(let detail): .downloadFailed(detail)
    }
  }

  private func installHaas() async {
    haasDeleteError = nil
    await manager.haas.install()
    if manager.haas.state == .installed { await correctUnavailableSelection() }
  }

  private func removeHaas() async {
    haasDeleteError = nil
    let token = haasDeleteOwner.begin()
    do {
      try await manager.haas.remove()
      await updateSpeechAnalyzerSelection(selection: $selection) {
        await manager.refreshReservedList(currentSelection: $0)
      }
    } catch {
      haasDeleteOwner.applyIfCurrent(token) { haasDeleteError = error.localizedDescription }
    }
  }


  func downloadLocale(_ item: LocaleItem) async {
    operations[item.normalizedKey] = .downloading
    do {
      try await manager.downloadLocale(item)
      await correctUnavailableSelection()
      operations[item.normalizedKey] = nil
    } catch {
      operations[item.normalizedKey] = .downloadFailed(error.localizedDescription)
    }
  }

  func releaseLocale(_ item: LocaleItem) async {
    let key = item.normalizedKey
    guard operations[key] != .releasing else { return }
    operations[key] = .releasing
    switch await manager.releaseLocale(item) {
    case .released:
      operations[key] = nil
      await correctUnavailableSelection()
    case .stillReserved:
      operations[key] = .releaseFailed
    }
  }

  private func correctUnavailableSelection() async {
    await languages.correctUnavailableSelection(selection) { selection = $0 }
  }
}

private struct AudioInputDeviceSection: View {
  @Binding var deviceUID: String?
  @Binding var deviceName: String?
  @State private var deviceManager = AudioDeviceManager()
  @State private var isTestingMicrophone = false

  private var isSelectedDeviceDisconnected: Bool {
    guard let uid = deviceUID else { return false }
    return !deviceManager.inputDevices.contains { $0.uid == uid }
  }

  var body: some View {
    Picker("Microphone", selection: $deviceUID) {
      Text("System Default").tag(String?.none)
      ForEach(deviceManager.inputDevices) { device in
        Text(device.name).tag(Optional(device.uid))
      }
      if isSelectedDeviceDisconnected, let uid = deviceUID {
        Text("\(deviceName ?? "Unknown device") (not connected)")
          .foregroundStyle(.secondary)
          .tag(Optional(uid))
      }
    }
    .onChange(of: deviceUID) { _, newUID in
      if let newUID,
        let device = deviceManager.inputDevices.first(where: { $0.uid == newUID })
      {
        deviceName = device.name
      } else if newUID == nil {
        deviceName = nil
      }
      deviceManager.startMonitoring(
        deviceUID: newUID,
        monitorInputLevel: isTestingMicrophone
      )
    }

    if isSelectedDeviceDisconnected {
      Text("Selected device is not available. Using system default.")
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    if deviceManager.monitoredDeviceSupportsVolume {
      AudioVolumeSettingsRow(label: Text("Input volume")) {
        Slider(
          value: Binding(
            get: { deviceManager.inputVolume },
            set: { deviceManager.setInputVolume($0) }
          ),
          in: 0...1
        ) {
          Text("Input volume")
        }
        .labelsHidden()
      }
    }

    HStack {
      InputLevelMeter(level: deviceManager.inputLevel)
      Button(isTestingMicrophone ? "Stop" : "Test") { isTestingMicrophone.toggle() }
        .accessibilityLabel(isTestingMicrophone ? "Stop testing microphone" : "Test microphone")
    }
    .onAppear {
      deviceManager.startMonitoring(deviceUID: deviceUID, monitorInputLevel: false)
    }
    .onChange(of: isTestingMicrophone) { _, isTesting in
      deviceManager.setInputLevelMonitoring(isTesting)
    }
    .onDisappear {
      isTestingMicrophone = false
      deviceManager.stopMonitoring()
    }
  }
}

#Preview("Enabled") {
  let defaults = UserDefaults(suiteName: "preview-voiceInput-enabled")!
  let settings = KoechoCore.Settings(defaults: defaults)
  settings.voiceInput.isVoiceInputEnabled = true
  let appState = AppState(settings: settings)
  return Form {
    VoiceInputSection(
      appState: appState,
      onChangeRecognition: { appState.changeRecognition($0) },
      languages: InputPanelLanguages()
    )
  }
  .formStyle(.grouped)
  .frame(width: 450, height: 420)
}

#Preview("Off") {
  let defaults = UserDefaults(suiteName: "preview-voiceInput-off")!
  let settings = KoechoCore.Settings(defaults: defaults)
  settings.voiceInput.isVoiceInputEnabled = false
  let appState = AppState(settings: settings)
  return Form {
    VoiceInputSection(
      appState: appState,
      onChangeRecognition: { appState.changeRecognition($0) },
      languages: InputPanelLanguages()
    )
  }
  .formStyle(.grouped)
  .frame(width: 450, height: 200)
}

@MainActor
private func languageManagementPreview(
  _ category: LanguageManagementSheet.Category, _ state: SpeechModelStatus, showsSecondModel: Bool = false
) -> some View {
  LanguageManagementSheet(
    selection: .constant("ja-JP"), haasLookahead: .constant(HaasLookahead.standard),
    languages: InputPanelLanguages(), category: category,
    preview: .init(appleLocales: previewAppleLanguages, haasState: state, showsSecondModel: showsSecondModel)
  )
  .frame(width: 460, height: 320)
}

private let previewAppleLanguages = [
  LocaleItem(identifier: "en-US", displayName: "English", normalizedKey: "en-Latn-US", isReserved: true),
  LocaleItem(identifier: "fr-FR", displayName: "French", normalizedKey: "fr-Latn-FR", isReserved: false),
  LocaleItem(identifier: "ja-JP", displayName: "Japanese", normalizedKey: "ja-Jpan-JP", isReserved: true),
]

#Preview("Manage Apple languages") { languageManagementPreview(.apple, .available) }
#Preview("Haas available") { languageManagementPreview(.other, .available) }
#Preview("Haas downloading") { languageManagementPreview(.other, .downloading(0.46)) }
#Preview("Haas preparing") { languageManagementPreview(.other, .preparing) }
#Preview("Haas installed") { languageManagementPreview(.other, .installed(deleteError: nil)) }
#Preview("Haas download failed") {
  languageManagementPreview(
    .other, .downloadFailed(String(localized: "There is not enough free disk space to install Haas."))
  )
}

#Preview("Haas delete failed") {
  languageManagementPreview(.other, .installed(deleteError: String(localized: "Permission denied.")))
}
#Preview("Two speech models") {
  languageManagementPreview(.other, .installed(deleteError: nil), showsSecondModel: true)
}

#Preview("Voice language choices") {
  let locales = previewAppleLanguages.filter(\.isReserved) + [SpeechAnalyzerLocaleManager.haasJapanese]
  return Picker("Language", selection: .constant(SpeechLocale.haasJapanese)) {
    ForEach(locales) { locale in Text(locale.displayLabel).tag(locale.identifier) }
  }
  .pickerStyle(.radioGroup)
  .padding()
  .frame(width: 360)
}
