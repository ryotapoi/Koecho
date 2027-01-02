import AppKit
import SwiftUI

struct PromptHearingDots: View {
  let text: String
  let isShowing: Bool

  var body: some View {
    let fontSize = NSFont.preferredFont(forTextStyle: .body).pointSize
    let size = HearingDotsView.size(fontSize: fontSize)
    HStack(alignment: .bottom, spacing: 0) {
      Text(text)
        .font(.body)
        .lineLimit(1)
        .hidden()
      HearingDots(isShowing: isShowing)
        .frame(width: size.width, height: size.height)
        .offset(y: size.height - HearingDotsView.overlapWithText(fontSize: fontSize))
    }
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}

private struct HearingDots: NSViewRepresentable {
  let isShowing: Bool

  func makeNSView(context: Context) -> HearingDotsView { HearingDotsView() }

  func updateNSView(_ dots: HearingDotsView, context: Context) {
    if isShowing { dots.show() } else { dots.hide() }
  }
}
