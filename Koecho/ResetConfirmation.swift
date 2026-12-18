import SwiftUI

extension View {
  func resetConfirmation(
    _ title: LocalizedStringResource,
    isPresented: Binding<Bool>,
    resetTitle: LocalizedStringResource,
    message: LocalizedStringResource,
    onConfirm: @escaping () -> Void
  ) -> some View {
    confirmationDialog(title, isPresented: isPresented, titleVisibility: .visible) {
      Button(resetTitle, role: .destructive, action: onConfirm)
    } message: {
      Text(message)
    }
  }
}
