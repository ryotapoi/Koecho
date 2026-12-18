import SwiftUI

struct GetterSubscript: SwiftUI.View {
  func row() -> Binding<Item> {
    Binding(
      get: { settings.items[index] },
      set: { settings.items[index] = $0 }
    )
  }

  func typedRow() -> Binding<Item> {
    SwiftUI.Binding<Item>(get: { items[index] }, set: update)
  }

  func row(for id: UUID) -> Binding<Item> {
    Binding(get: { items.first(where: { $0.id == id }) ?? fallback }, set: update)
  }

  func ordinaryGetter() {
    other(get: { items[index] })
  }
}

struct Other {
  func row() -> Binding<Item> {
    Binding(get: { items[index] }, set: update)
  }
}
