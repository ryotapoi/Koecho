import SwiftUI

struct ProjectedSubscript: View {
  var body: some View {
    Row(item: $items[index])
    Row(item: $settings.items[index])
    Row(item: self.$items[index])
    Text(items[index].name)
    Text(layout { $0[.leading] })
  }
}

struct Other {
  func operation() {
    use($items[index])
  }
}
