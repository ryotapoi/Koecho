import AppKit

func edit(_ view: NSTextView, range: NSRange, text: String, attributes: [NSAttributedString.Key: Any]) {
  view.textStorage?.replaceCharacters(in: range, with: text)
  let storage = view.textStorage!
  storage.beginEditing()
  let alias = storage
  alias.setAttributes(attributes, range: range)
  guard let optionalStorage = view.textStorage else { return }
  optionalStorage.endEditing()
  if let attributed = view.textStorage {
    attributed.mutableString.setString(text)
  }
}

func read(_ view: NSTextView, text: String, range: NSRange) {
  let storage = view.textStorage
  _ = storage?.attributes(at: 0, effectiveRange: nil)
  _ = view.textStorage?.length
  _ = view.textStorage?.mutableString.length
  _ = "view.textStorage?.beginEditing()"
  _ = view.value(forKey: "textStorage")
  view.insertText(text, replacementRange: range)
}

func editThroughBranches(_ view: NSTextView, temporary: NSTextStorage?) {
  let storage = view.textStorage
  if let storage = temporary {
    _ = storage.length
    view.textStorage?.beginEditing()
  } else {
    storage?.mutableString.setString("edited")
    view.textStorage?.endEditing()
  }
}

func bindThroughTernary(_ view: NSTextView, useVisible: Bool) {
  let storage = useVisible ? view.textStorage : NSTextStorage()
  storage?.mutableString.setString("edited")
}

func bindThroughFallback(_ view: NSTextView, text: String) {
  let storage = view.textStorage ?? NSTextStorage()
  storage.mutableString.setString(text)
}

func bindThroughCapture(_ view: NSTextView, text: String) {
  let change = { [storage = view.textStorage] in
    storage?.mutableString.setString(text)
  }
  _ = change
}

func replaceWithIndependentStorage(_ view: NSTextView) {
  var storage = view.textStorage
  _ = storage?.length
  do {
    storage = NSTextStorage()
  }
  storage?.mutableString.setString("off-screen text")
}

func readInsideDo(_ view: NSTextView) {
  do {
    _ = view.textStorage?.length
  }
}

func align(_ view: NSTextView, range: NSRange) {
  view.textStorage?.setAlignment(.center, range: range)
}

func editIndependentStorage() {
  let storage = NSTextStorage()
  storage.mutableString.setString("off-screen text")
}

final class OutsideTextView: NSTextView {
  func references(_ other: NSTextView) {
    _ = textStorage
    _ = \NSTextView.textStorage
    _ = (self.textStorage, other.textStorage)
    _ = self.`textStorage`
  }
}
