import AppKit
import FileWorkspaceCore
import XCTest

/// Review L2: a switch from a named theme back to System puts the editor's own colors back — above
/// all the typing color, which must be the dynamic text color, never whatever the file's first token
/// happened to be colored when the look was captured.
@MainActor
final class SystemEditorLookTests: XCTestCase {
  /// The editor as `CodeEditorView` makes it: dynamic system colors, then a syntax-colored file.
  private func editor() -> NSTextView {
    let textView = NSTextView()
    textView.isRichText = false
    textView.backgroundColor = .textBackgroundColor
    textView.textColor = .textColor
    textView.textStorage?.setAttributedString(
      NSAttributedString(string: "let x = 1", attributes: [.foregroundColor: NSColor.systemPink]))
    return textView
  }

  func testASwitchBackToSystemTypesInTheSystemTextColor() {
    let textView = editor()
    let system = SystemEditorLook(textView)
    // A named theme's look.
    textView.backgroundColor = .black
    textView.textColor = .white
    textView.insertionPointColor = .orange
    system.restore(textView)
    XCTAssertEqual(textView.typingAttributes[.foregroundColor] as? NSColor, .textColor)
    XCTAssertEqual(textView.backgroundColor, .textBackgroundColor)
    XCTAssertNotEqual(textView.insertionPointColor, .orange, "the view's own caret color is back")
  }
}
