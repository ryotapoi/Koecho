func selectors() {
  let unqualified = #selector(startDictation(_:))
  let qualified = #selector(NSResponder.startDictation(_:))
  let direct = Selector("startDictation:")
  let foundation = Foundation.NSSelectorFromString(#"startDictation:"#)
  let objectiveC = ObjectiveC.Selector.init("startDictation")
  let parenthesized = Selector(("startDictation:"))
  let foundationSelector = Foundation.Selector((("startDictation:")))
  let parenthesizedFunctionArgument = NSSelectorFromString(("startDictation:"))
  let note = "startDictation:"
  let otherReference = #selector(NSResponder.restartDictation(_:))
  let otherSelector = Selector("startDictationForInput:")
  let constructed = NSSelectorFromString(note)
  let parenthesizedVariable = Foundation.Selector((note))
  let otherParenthesizedSelector = NSSelectorFromString(("startDictationForInput:"))
  let customSelector = custom.Selector("startDictation:")
}
