import KoechoCore
import SwiftUI

struct HaasOptionsButton: View {
  @Binding var selection: HaasLookahead
  @State private var isPresented = false

  var body: some View {
    Button("Options…") { isPresented = true }
      .buttonStyle(.bordered)
      .popover(isPresented: $isPresented, arrowEdge: .bottom) {
        HaasLookaheadPicker(selection: $selection)
      }
  }
}

struct HaasLookaheadPicker: View {
  @Binding var selection: HaasLookahead

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Picker("Lookahead", selection: $selection) {
        ForEach(HaasLookahead.allCases, id: \.self) { lookahead in
          label(for: lookahead).tag(lookahead)
        }
      }
      .pickerStyle(.radioGroup)
      Text("Shorter shows text sooner. Longer listens further ahead before deciding.")
        .font(.caption)
        .foregroundStyle(.secondary)
      Text("Applies the next time Haas starts listening.")
        .font(.caption)
        .foregroundStyle(.secondary)
    }
    .padding(16)
    .frame(width: 300, alignment: .leading)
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
