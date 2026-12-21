import AppKit
import Foundation
import SwiftUI
import Testing

@testable import Koecho

@MainActor
@Suite(.failOnUnexpectedAppInput)
struct InputLevelMeterAccessibilityTests {
  @Test(arguments: [(Float(0), "Input Level, 0%"), (0.6, "Input Level, 60%")])
  func exposesCurrentLevelOnNamedElement(level: Float, expectedLabel: String) throws {
    let host = NSHostingView(
      rootView: InputLevelMeter(level: level)
        .environment(\.accessibilityEnabled, true)
        .environment(\.locale, Locale(identifier: "en_US"))
    )
    let window = TestWindow(contentViewController: NSViewController())
    window.contentView = host
    window.setContentSize(NSSize(width: 200, height: 20))
    defer {
      window.contentView = nil
      window.close()
    }
    host.layoutSubtreeIfNeeded()

    let children = try #require(host.accessibilityChildren())
    #expect(children.count == 1)
    let meter = try #require(children.first) as AnyObject
    // SwiftUI exposes these Objective-C selectors without conforming to NSAccessibilityProtocol.
    let label =
      meter.perform(#selector(NSAccessibilityProtocol.accessibilityLabel))?
      .takeUnretainedValue() as? String
    let value =
      meter.perform(#selector(NSAccessibilityProtocol.accessibilityValue))?
      .takeUnretainedValue() as? NSNumber
    #expect(label == expectedLabel)
    #expect(value?.floatValue == level)
  }
}
