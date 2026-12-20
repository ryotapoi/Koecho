func detect() {
  Timer.scheduledTimer(withTimeInterval: 1, repeats: false) { _ in }
  DispatchQueue.main.asyncAfter(deadline: .now() + 1) {}
  Task { await detectTap() }
}
