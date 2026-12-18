import KoechoCore
import SwiftUI

struct ShortcutKeyRow: View {
  let label: LocalizedStringResource
  @Binding var shortcutKey: ShortcutKey?

  var body: some View {
    HStack {
      Text(label)
      Spacer()
      ShortcutKeyRecorder(label: label, shortcutKey: $shortcutKey)
        .frame(width: 120)
    }
  }
}
