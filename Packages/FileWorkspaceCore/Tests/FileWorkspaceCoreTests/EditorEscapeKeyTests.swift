import AppKit
import XCTest

@testable import FileWorkspaceCore

/// Esc in the editor's text closes an open Find bar (VS Code; corc ruling 2026-10-02), from the text
/// view's delegate, never a window-wide key. The key goes the way AppKit sends it: a key-down to the
/// window, then the text view's key bindings. An off-screen window that is never shown.
@MainActor
final class EditorEscapeKeyTests: XCTestCase {
  /// The editor's delegate, as `CodeEditorView.Coordinator` answers `doCommandBy`.
  final class Delegate: NSObject, NSTextViewDelegate {
    var isBarOpen = true
    var closes = 0

    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
      EditorEscapeKey.handle(commandSelector, in: textView) {
        guard isBarOpen else { return false }
        isBarOpen = false
        closes += 1
        return true
      }
    }
  }

  /// Next in the responder chain after the text: sees an Esc the text view did not keep.
  final class Behind: NSResponder {
    var cancels = 0
    override func cancelOperation(_ sender: Any?) { cancels += 1 }
  }

  private var window: NSWindow!
  private var text: NSTextView!
  private var delegate: Delegate!
  private var behind: Behind!

  override func setUp() async throws {
    try await super.setUp()
    _ = NSApplication.shared
    window = NSWindow(
      contentRect: NSRect(x: -10_000, y: -10_000, width: 600, height: 400), styleMask: [.titled],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    text = NSTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
    text.string = "line one\nline two\n"
    delegate = Delegate()
    text.delegate = delegate
    window.contentView = text
    behind = Behind()
    behind.nextResponder = window
    text.nextResponder = behind
    XCTAssertTrue(window.makeFirstResponder(text))
    text.setSelectedRange(NSRange(location: 4, length: 0))
  }

  override func tearDown() async throws {
    window.close()
    window = nil
    try await super.tearDown()
  }

  private func pressEscape() {
    let escape = NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
      windowNumber: window.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
      isARepeat: false, keyCode: 53)!
    window.sendEvent(escape)
    RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
  }

  func testEscInTheTextClosesTheOpenFindBarAndTypingStays() {
    pressEscape()

    XCTAssertEqual(delegate.closes, 1)
    XCTAssertFalse(delegate.isBarOpen)
    XCTAssertEqual(behind.cancels, 0, "the Esc that closed the bar went on as well")
    XCTAssertTrue(window.firstResponder === text)
    XCTAssertEqual(text.string, "line one\nline two\n")
    XCTAssertEqual(text.selectedRange(), NSRange(location: 4, length: 0), "the caret moved")
  }

  /// With the bar closed, Esc does what it always did: it goes on up the responder chain, and nothing
  /// here closes or changes anything.
  func testEscWithTheBarClosedIsLeftAlone() {
    delegate.isBarOpen = false

    pressEscape()

    XCTAssertEqual(delegate.closes, 0)
    XCTAssertEqual(behind.cancels, 1, "the delegate kept an Esc it did nothing with")
    XCTAssertTrue(window.firstResponder === text)
    XCTAssertEqual(text.string, "line one\nline two\n")
  }

  /// While an input method is composing, Esc is the input method's: the bar stays open.
  func testEscWhileComposingLeavesTheBarOpen() {
    text.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
    XCTAssertTrue(text.hasMarkedText())

    pressEscape()

    XCTAssertEqual(delegate.closes, 0)
    XCTAssertTrue(delegate.isBarOpen)
  }

  /// Only Esc: Return and the other key commands in the text never touch the bar.
  func testOtherKeyCommandsLeaveTheBarOpen() {
    text.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    text.doCommand(by: #selector(NSResponder.moveDown(_:)))

    XCTAssertEqual(delegate.closes, 0)
    XCTAssertTrue(delegate.isBarOpen)
  }
}
