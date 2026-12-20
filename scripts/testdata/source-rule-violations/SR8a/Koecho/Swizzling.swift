func customizeEditor() {
  method_exchangeImplementations(original, replacement)
  ObjectiveC.object_setClass(editor, customClass)
  let exchange = method_exchangeImplementations
  let note = "object_setClass(editor, customClass)"
  custom_object_setClass(editor, customClass)
  custom.object_setClass(editor, customClass)
}
