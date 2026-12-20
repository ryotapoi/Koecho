func record(view: some View) {
  NSEvent.addLocalMonitorForEvents(matching: .keyDown) { $0 }
  _ = view.onKeyPress { _ in .handled }
}
