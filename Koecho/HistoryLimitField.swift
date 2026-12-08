import AppKit
import SwiftUI

struct HistoryLimitField: View {
  let title: LocalizedStringKey
  @Binding var value: Int?
  let defaultValue: Int
  let onChange: () -> Void
  @Environment(\.locale) private var locale

  init(
    _ title: LocalizedStringKey, value: Binding<Int?>, defaultValue: Int,
    onChange: @escaping () -> Void
  ) {
    self.title = title
    _value = value
    self.defaultValue = defaultValue
    self.onChange = onChange
  }

  var body: some View {
    LabeledContent(title) {
      CommittedField(
        value: $value, defaultValue: defaultValue, format: .number.locale(locale),
        onChange: onChange
      )
      .accessibilityLabel(Text(title))
    }
  }

  private struct CommittedField: NSViewRepresentable {
    @Binding var value: Int?
    let defaultValue: Int
    let format: IntegerFormatStyle<Int>
    let onChange: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(field: self) }

    func makeNSView(context: Context) -> NSTextField {
      let textField = NSTextField(string: "")
      textField.delegate = context.coordinator
      return textField
    }

    func updateNSView(_ textField: NSTextField, context: Context) {
      context.coordinator.field = self
      textField.placeholderString = defaultValue.formatted(format)
      if textField.currentEditor() == nil {
        textField.stringValue = value?.formatted(format) ?? ""
      }
    }

    func parseLimit(_ input: String) -> Int? {
      let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
      let formatter = NumberFormatter()
      formatter.locale = format.locale
      formatter.numberStyle = .decimal
      formatter.allowsFloats = false
      formatter.exponentSymbol = ""
      let signOptions: String.CompareOptions = [.anchored, .widthInsensitive]
      if let plus = text.range(of: formatter.plusSign, options: signOptions)
        ?? text.range(of: "+", options: signOptions)
      {
        formatter.positivePrefix = String(text[plus])
      }

      let fullRange = NSRange(text.startIndex..., in: text)
      var parsedRange = fullRange
      var parsedValue: AnyObject?
      guard (try? formatter.getObjectValue(&parsedValue, for: text, range: &parsedRange)) != nil,
        parsedRange == fullRange
      else { return nil }
      return parsedValue as? Int
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
      var field: CommittedField

      init(field: CommittedField) {
        self.field = field
      }

      func controlTextDidEndEditing(_ notification: Notification) {
        guard let textField = notification.object as? NSTextField else { return }
        let previousValue = field.value
        let movement = notification.userInfo?["NSTextMovement"] as? Int
        if movement != NSTextMovement.cancel.rawValue,
          let value = field.parseLimit(textField.stringValue),
          value != previousValue
        {
          field.value = value
        }
        textField.stringValue = field.value?.formatted(field.format) ?? ""
        if field.value != previousValue { field.onChange() }
      }
    }
  }
}
