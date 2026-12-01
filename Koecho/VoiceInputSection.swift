import KoechoCore
import KoechoPlatform
import Speech
import SwiftUI

struct VoiceInputSection: View {
  let appState: AppState
  private var voiceInput: VoiceInputSettings { appState.settings.voiceInput }
  let onSpeechLocalesChanged: @MainActor () async -> Void

  var voiceInputEnabled: Binding<Bool> {
    Binding(
      get: { voiceInput.isVoiceInputEnabled },
      set: { enabled in appState.changeRecognition(.enabled(enabled)) }
    )
  }

  var body: some View {
    @Bindable var voiceInput = voiceInput
    Section("Voice Input") {
      Toggle("Enable voice input", isOn: voiceInputEnabled)
        .disabled(!appState.inputPanel.canChangeRecognition)
      SpeechAnalyzerLanguageSection(
        selection: Binding(
          get: { voiceInput.speechAnalyzerLocale },
          set: { appState.changeRecognition(.language($0)) }
        ),
        isSelectionDisabled: !appState.inputPanel.canChangeRecognition,
        onSpeechLocalesChanged: onSpeechLocalesChanged
      )
    }
    Section("Microphone Settings") {
      AudioInputDeviceSection(
        deviceUID: $voiceInput.audioInputDeviceUID,
        deviceName: $voiceInput.audioInputDeviceName,
        isVoiceInputEnabled: voiceInput.isVoiceInputEnabled
      )
    }
  }
}

// MARK: - SpeechAnalyzerLanguageSection

private struct SpeechAnalyzerLanguageSection: View {
  @Binding var selection: String
  let isSelectionDisabled: Bool
  let onSpeechLocalesChanged: @MainActor () async -> Void

  @State private var manager = SpeechAnalyzerLocaleManager()
  @State private var isManageSheetPresented = false

  var body: some View {
    Group {
      if manager.isLoading {
        ProgressView("Loading languages…")
          .controlSize(.small)
      } else {
        VStack(alignment: .leading, spacing: 4) {
          if manager.reservedLocales.isEmpty {
            Text("No languages downloaded")
              .foregroundStyle(.secondary)
          } else {
            Picker("Language", selection: $selection) {
              ForEach(manager.reservedLocales) { locale in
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
          } else if let downloadError = manager.downloadError {
            Text(downloadError)
              .font(.caption).foregroundStyle(.red)
          }
        }

        HStack {
          Spacer()
          Button("Manage Languages…") { isManageSheetPresented = true }
            .buttonStyle(.bordered)
        }
      }
    }
    .task {
      await loadInitialSpeechAnalyzerSelection(selection: $selection) { initialSelection in
        await manager.loadLocales(currentSelection: initialSelection)
      }
    }
    .task(id: selection) {
      guard !manager.isLoading else { return }
      manager.clearDownloadError()
      await manager.downloadAsset(for: selection, currentSelection: selection)
      guard !Task.isCancelled else { return }
      await onSpeechLocalesChanged()
    }
    .sheet(
      isPresented: $isManageSheetPresented,
      onDismiss: {
        Task {
          if let corrected = await manager.refreshReservedList(currentSelection: selection) {
            selection = corrected
          }
        }
      }
    ) {
      LanguageManagementSheet(
        manager: manager,
        onSpeechLocalesChanged: onSpeechLocalesChanged
      )
    }
  }
}

@MainActor
func loadInitialSpeechAnalyzerSelection(
  selection: Binding<String>,
  load: @MainActor (String) async -> String?
) async {
  let initialSelection = selection.wrappedValue
  let corrected = await load(initialSelection)
  guard !Task.isCancelled, selection.wrappedValue == initialSelection,
    let corrected
  else { return }
  selection.wrappedValue = corrected
}

// MARK: - LanguageManagementSheet

private struct LanguageManagementSheet: View {
  let manager: SpeechAnalyzerLocaleManager
  let onSpeechLocalesChanged: @MainActor () async -> Void

  @Environment(\.dismiss) private var dismiss
  @State private var downloadingIdentifiers: Set<String> = []
  @State private var errors: [String: String] = [:]

  var body: some View {
    NavigationStack {
      List {
        ForEach(manager.allLocales) { item in
          VStack(alignment: .leading) {
            HStack {
              VStack(alignment: .leading) {
                Text(item.displayName)
                Text(item.identifier).font(.caption).foregroundStyle(.secondary)
              }
              Spacer()
              if downloadingIdentifiers.contains(item.identifier) {
                ProgressView().controlSize(.small)
              } else if item.isReserved {
                Button("Release") {
                  Task { await releaseLocale(item) }
                }
                .buttonStyle(.bordered)
              } else {
                Button("Download") {
                  Task { await downloadLocale(item) }
                }
                .buttonStyle(.borderedProminent)
              }
            }
            if let error = errors[item.identifier] {
              Text(error).font(.caption).foregroundStyle(.red)
            }
          }
        }
      }
      .navigationTitle("Manage Languages")
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") { dismiss() }
        }
      }
    }
    .frame(minWidth: 400, minHeight: 300)
  }

  private func downloadLocale(_ item: LocaleItem) async {
    downloadingIdentifiers.insert(item.identifier)
    errors[item.identifier] = nil
    do {
      try await manager.downloadLocale(item)
      await onSpeechLocalesChanged()
    } catch {
      errors[item.identifier] = String(localized: "Download failed: \(error.localizedDescription)")
    }
    downloadingIdentifiers.remove(item.identifier)
  }

  private func releaseLocale(_ item: LocaleItem) async {
    await manager.releaseLocale(item)
    await onSpeechLocalesChanged()
  }
}

// MARK: - AudioInputDeviceSection

private struct AudioInputDeviceSection: View {
  @Binding var deviceUID: String?
  @Binding var deviceName: String?
  let isVoiceInputEnabled: Bool
  @State private var deviceManager = AudioDeviceManager()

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
        monitorInputLevel: isVoiceInputEnabled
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

    InputLevelMeter(level: deviceManager.inputLevel)
      .onAppear {
        deviceManager.startMonitoring(
          deviceUID: deviceUID,
          monitorInputLevel: isVoiceInputEnabled
        )
      }
      .onChange(of: isVoiceInputEnabled) { _, isEnabled in
        deviceManager.setInputLevelMonitoring(isEnabled)
      }
      .onDisappear { deviceManager.stopMonitoring() }
  }
}

// MARK: - Previews

#Preview("Enabled") {
  let defaults = UserDefaults(suiteName: "preview-voiceInput-enabled")!
  let settings = KoechoCore.Settings(defaults: defaults)
  settings.voiceInput.isVoiceInputEnabled = true
  return Form {
    VoiceInputSection(appState: AppState(settings: settings), onSpeechLocalesChanged: {})
  }
  .formStyle(.grouped)
  .frame(width: 450, height: 200)
}

#Preview("Off") {
  let defaults = UserDefaults(suiteName: "preview-voiceInput-off")!
  let settings = KoechoCore.Settings(defaults: defaults)
  settings.voiceInput.isVoiceInputEnabled = false
  return Form {
    VoiceInputSection(appState: AppState(settings: settings), onSpeechLocalesChanged: {})
  }
  .formStyle(.grouped)
  .frame(width: 450, height: 200)
}
