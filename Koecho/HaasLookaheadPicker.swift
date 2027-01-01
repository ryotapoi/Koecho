import KoechoCore
import SwiftUI

struct HaasOptionsButton: View {
  @Binding var selection: HaasLookahead
  @State private var isPresented = false

  var body: some View {
    Button {
      isPresented = true
    } label: {
      Label("Haas Options", systemImage: "gearshape")
        .labelStyle(.iconOnly)
        .foregroundStyle(Color(nsColor: .secondaryLabelColor))
        .frame(minWidth: 24, minHeight: 22)
        .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .help("Haas Options")
    .popover(isPresented: $isPresented, arrowEdge: .bottom) {
      HaasLookaheadPicker(selection: $selection)
        .font(.body)
    }
    .padding(.horizontal, -6)
    .padding(.vertical, -4)
  }
}

struct HaasLookaheadPicker: View {
  @Binding var selection: HaasLookahead

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text("Lookahead")
          .accessibilityHidden(true)
        Spacer(minLength: 16)
        Picker("Lookahead", selection: $selection) {
          ForEach(HaasLookahead.allCases, id: \.self) { lookahead in
            label(for: lookahead).tag(lookahead)
          }
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .fixedSize()
      }
      VStack(alignment: .leading, spacing: 2) {
        Text("Shorter shows text sooner.")
        Text("Longer listens further ahead before deciding.")
      }
      .font(.caption)
      .foregroundStyle(.secondary)
      Text("Applies the next time Haas starts listening.")
        .font(.caption)
        .foregroundStyle(.secondary)
    }
    .padding(16)
    .fixedSize(horizontal: true, vertical: false)
  }

  private func label(for lookahead: HaasLookahead) -> Text {
    switch lookahead {
    case .short: Text("Short (0.56 sec)")
    case .standard: Text("Standard (0.8 sec)")
    case .long: Text("Long (1.1 sec)")
    }
  }
}

#Preview("Haas options") {
  @Previewable @State var selection = HaasLookahead.standard
  HaasLookaheadPicker(selection: $selection)
}
