struct HaasSpeechProgress {
  struct Delivery: Equatable {
    var finals: [String] = []
    var preview: String?
  }

  private var open = ""

  mutating func receive(_ update: HaasUpdate) -> Delivery {
    var delivery = Delivery()
    for phrase in update.committed {
      if !phrase.isEmpty || !open.isEmpty { delivery.finals.append(phrase) }
      open = ""
    }
    let previous = open
    open = update.open
    if open != previous { delivery.preview = open }
    return delivery
  }

}
