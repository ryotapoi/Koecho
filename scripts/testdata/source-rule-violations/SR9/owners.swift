import SwiftUI


final class CrossFileOwner {
  var locales: [String] = []
}

struct CrossFileView: SwiftUI.View {
  var locales: [String] {
    get { [] }
    nonmutating set {}
  }

  var body: some View { EmptyView() }
}
