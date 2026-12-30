import HaasRecognition

struct HaasSpeechProgress {
  struct Delivery: Equatable {
    var finals: [String] = []
    var preview: String?
  }

  private var open = ""
  private var capturedCount = 0

  var preview: String { uncaptured(open) }

  mutating func capturePreview() {
    capturedCount = open.unicodeScalars.count
  }

  mutating func receive(_ update: HaasUpdate) -> Delivery {
    var delivery = Delivery()
    for phrase in update.committed {
      let final = uncaptured(phrase)
      if !final.isEmpty || !preview.isEmpty { delivery.finals.append(final) }
      open = ""
      capturedCount = 0
    }
    let previous = preview
    if !update.open.unicodeScalars.starts(with: open.unicodeScalars) { capturedCount = 0 }
    open = update.open
    if preview != previous { delivery.preview = preview }
    return delivery
  }

  private func uncaptured(_ text: String) -> String {
    String(text.unicodeScalars.dropFirst(capturedCount))
  }
}
