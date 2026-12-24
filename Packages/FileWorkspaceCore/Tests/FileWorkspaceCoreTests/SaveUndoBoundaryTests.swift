import AppKit
import XCTest

@testable import FileWorkspaceCore

/// Types into a real NSTextView with undo, the way keystrokes do: after each keystroke one pass of
/// the run loop (no waiting) closes that event's undo group, as AppKit does after every key event.
@MainActor
final class SaveUndoBoundaryTests: XCTestCase {
  private var window: NSWindow!
  private var textView: NSTextView!
  private var undoManager: UndoManager!

  override func setUp() async throws {
    _ = NSApplication.shared
    window = NSWindow(
      contentRect: NSRect(x: -10_000, y: -10_000, width: 400, height: 200), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
    textView.isRichText = false
    textView.allowsUndo = true
    window.contentView?.addSubview(textView)
    window.makeFirstResponder(textView)
    undoManager = try XCTUnwrap(textView.undoManager)
  }

  override func tearDown() async throws {
    window.close()
    window = nil
    textView = nil
    undoManager = nil
  }

  /// Typing, one key event at a time.
  private func type(_ text: String) {
    for character in text {
      textView.insertText(String(character), replacementRange: NSRange(location: NSNotFound, length: 0))
      RunLoop.current.run(mode: .default, before: .distantPast)
    }
  }

  func testUndoAfterASaveUndoesOnlyTheTypingSinceTheSave() {
    let boundary = SaveUndoBoundary(saveCount: 0)
    type("AAA")

    boundary.update(saveCount: 1, textView: textView)
    type("BBB")
    undoManager.undo()

    XCTAssertEqual(textView.string, "AAA")
  }

  /// The same save count again (a re-render with nothing saved) is not a save.
  func testAnUnchangedSaveCountLeavesTypingCoalesced() {
    let boundary = SaveUndoBoundary(saveCount: 3)
    type("AAA")

    boundary.update(saveCount: 3, textView: textView)
    type("BBB")
    undoManager.undo()

    XCTAssertEqual(textView.string, "")
  }
}
