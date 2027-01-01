import SwiftUI

struct SpeechModelRow<Metadata: View, Controls: View>: View {
  let name: String
  @ViewBuilder let metadata: () -> Metadata
  @ViewBuilder let controls: () -> Controls

  var body: some View {
    HStack {
      VStack(alignment: .leading, spacing: 2) {
        Text(name)
        metadata().font(.caption)
      }
      Spacer()
      controls()
    }
  }
}

enum SpeechModelStatus {
  case available
  case downloading(Double)
  case preparing
  case installed(deleteError: String?)
  case downloadFailed(String)

  var isInstalling: Bool {
    switch self {
    case .downloading, .preparing: true
    case .available, .installed, .downloadFailed: false
    }
  }
}

struct OtherSpeechModelRow<Options: View>: View {
  let name: String
  let size: Text
  let status: SpeechModelStatus
  let showLicense: () -> Void
  let download: () -> Void
  let delete: () -> Void
  @ViewBuilder let options: () -> Options

  var body: some View {
    VStack(alignment: .leading) {
      SpeechModelRow(name: name) {
        HStack(alignment: .firstTextBaseline) {
          size
            .foregroundStyle(.secondary)
            .frame(minWidth: 60, alignment: .leading)
          Button(action: showLicense) {
            Text("License").foregroundStyle(Color(nsColor: .linkColor))
          }
          .buttonStyle(.plain)
          .accessibilityAddTraits(.isLink)
        }
      } controls: {
        HStack {
          options()
          installButton.frame(width: 96, alignment: .trailing)
        }
      }
      statusDetail
    }
  }

  @ViewBuilder private var installButton: some View {
    switch status {
    case .installed:
      Button("Delete", action: delete).buttonStyle(.bordered)
    case .available, .downloading, .preparing, .downloadFailed:
      Button("Download", action: download)
        .buttonStyle(.borderedProminent)
        .disabled(status.isInstalling)
    }
  }

  @ViewBuilder private var statusDetail: some View {
    switch status {
    case .available:
      EmptyView()
    case .downloading(let progress):
      ProgressView(value: progress) {
        HStack {
          Text("Downloading model…")
          Spacer()
          Text(progress, format: .percent.precision(.fractionLength(0)))
            .monospacedDigit()
            .accessibilityHidden(true)
        }
      }
      .font(.caption)
      .controlSize(.small)
    case .preparing:
      HStack {
        ProgressView()
          .controlSize(.small)
          .accessibilityHidden(true)
        Text("Preparing speech model…")
      }
      .font(.caption)
      .foregroundStyle(.secondary)
    case .installed(let deleteError):
      if let deleteError {
        Text("Could not delete the model: \(deleteError)")
          .font(.caption).foregroundStyle(.red)
          .fixedSize(horizontal: false, vertical: true)
      }
    case .downloadFailed(let detail):
      Text(.downloadFailed(detail))
        .font(.caption).foregroundStyle(.red)
        .fixedSize(horizontal: false, vertical: true)
    }
  }
}
