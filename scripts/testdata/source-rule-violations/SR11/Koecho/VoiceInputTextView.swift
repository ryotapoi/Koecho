func edit(_ view: NSTextView) {
  let storage = view.textStorage!
  storage.deleteCharacters(in: range)
}
