import AppKit
import KoechoCore
import SwiftUI

struct VoiceInputTextEditor: NSViewRepresentable {
  var text: String
  var placeholder: String?
  var isDisabled: Bool
  var replacementRules: [ReplacementRule]
  var isAutoReplacementEnabled: Bool
  var onRefreshReplacementCandidates: () -> Void
  var onTextChanged: (String) -> Void
  var onAddReplacementRule: (String) -> Void
  var onViewCreated: (VoiceInputTextView) -> Void

  func makeCoordinator() -> Coordinator {
    Coordinator()
  }

  func makeNSView(context: Context) -> NSScrollView {
    let textView = VoiceInputTextView()
    textView.isRichText = false
    textView.allowsUndo = true
    textView.isAutomaticQuoteSubstitutionEnabled = false
    textView.isAutomaticDashSubstitutionEnabled = false
    textView.drawsBackground = false
    textView.font = .systemFont(ofSize: NSFont.systemFontSize)
    textView.textContainerInset = NSSize(width: 5, height: 8)
    textView.isVerticallyResizable = true
    textView.isHorizontallyResizable = false
    textView.textContainer?.widthTracksTextView = true
    textView.isEditable = !isDisabled

    textView.onTextChanged = onTextChanged
    textView.onAddReplacementRule = onAddReplacementRule

    context.coordinator.textView = textView

    let scrollView = NSScrollView()
    scrollView.hasVerticalScroller = true
    scrollView.hasHorizontalScroller = false
    scrollView.drawsBackground = false
    scrollView.documentView = textView

    textView.minSize = NSSize(width: 0, height: 0)
    textView.maxSize = NSSize(
      width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)

    onViewCreated(textView)

    return scrollView
  }

  func updateNSView(_ scrollView: NSScrollView, context: Context) {
    guard let textView = context.coordinator.textView else { return }

    textView.onTextChanged = onTextChanged
    textView.onAddReplacementRule = onAddReplacementRule

    textView.placeholder = placeholder
    textView.synchronizeFromModel(text: text, isEditable: !isDisabled)
    onRefreshReplacementCandidates()
  }

  final class Coordinator {
    var textView: VoiceInputTextView?
  }
}

#Preview("Hearing Dots") {
  HearingDotsPreview()
}

private struct HearingDotsPreview: View {
  private struct Example: Identifiable {
    let id: String
    let text: String
    let position: Int
    var placeholder: String?
  }

  private static let examples = [
    Example(id: "Empty", text: "", position: 0, placeholder: "聞き取り中…"),
    Example(id: "End", text: "今日は天気がいい", position: 8),
    Example(id: "Middle", text: "一行目の途中に入れる文字。二行目は動かない。", position: 5),
    Example(id: "English", text: "Happy typing on any day, enjoy paging", position: 6),
    Example(id: "Right edge", text: "右端まで文字が並んでいて次", position: 11),
    Example(id: "Bottom", text: "一行目\n二行目\n三行目\n四行目", position: 15),
  ]

  @State private var editors: [String: VoiceInputTextView] = [:]

  var body: some View {
    VStack(spacing: 8) {
      ForEach(Self.examples) { example in
        VoiceInputTextEditor(
          text: example.text, placeholder: example.placeholder, isDisabled: false, replacementRules: [],
          isAutoReplacementEnabled: false, onRefreshReplacementCandidates: {}, onTextChanged: { _ in },
          onAddReplacementRule: { _ in },
          onViewCreated: { editor in Task { editors[example.id] = editor } }
        )
        .frame(width: 170, height: 52)
        .border(.separator)
      }
    }
    .padding()
    .task {
      while !Task.isCancelled {
        for example in Self.examples {
          editors[example.id]?.scrollRangeToVisible(NSRange(location: example.position, length: 0))
          editors[example.id]?.showHearingDots(at: example.position)
        }
        try? await Task.sleep(for: .milliseconds(300))
      }
    }
  }
}
