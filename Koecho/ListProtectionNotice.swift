import SwiftUI

struct ListProtectionNotice: View {
  let message: LocalizedStringResource
  let resetTitle: LocalizedStringResource
  let onReset: () -> Void

  var body: some View {
    HStack {
      Label(message, systemImage: "exclamationmark.triangle.fill")
        .foregroundStyle(.orange)
      Spacer()
      Button(resetTitle, role: .destructive, action: onReset)
    }
    .padding()
    .background(.quaternary)
  }
}
