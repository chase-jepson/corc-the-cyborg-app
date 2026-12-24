import AppKit
import XCTest

@testable import CorcAvatarHost

private final class ShownWindow: NSWindow {
  var shown = true
  var minimized = false
  override var isVisible: Bool { shown }
  override var isMiniaturized: Bool { minimized }
}

/// A distinct running-app instance for each focus owner, even when two apps have the same name.
private final class ForegroundApp: NSRunningApplication, @unchecked Sendable {
  var exited = false
  override var isTerminated: Bool { exited }
  override func isEqual(_ object: Any?) -> Bool { self === (object as AnyObject?) }
  override var hash: Int { ObjectIdentifier(self).hashValue }
}

/// Real AppKit controls and field editor in windows kept far off every display.
@MainActor
final class CorcQuestionInputTests: XCTestCase {
  private var keys: FakeKeyWindows!
  private var workspace: NSWindow!
  private var panel: CorcPanelWindow!
  private var field: CorcQuestionInput!
  private var focused: [Bool] = []
  private var draft = ""
  private var submitted: [String] = []
  private var composition: [Bool] = []
  private var acceptsSubmit = true
  private var escapes = 0
  private var foreground: NSRunningApplication? = ForegroundApp()
  private var dockedReleases = 0

  override func setUp() async throws {
    _ = NSApplication.shared
    keys = FakeKeyWindows()
    keys.install()
    workspace = ShownWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 400, height: 200),
                         styleMask: [.titled], backing: .buffered, defer: false)
    workspace.isReleasedWhenClosed = false
    let prior = NSTextField(frame: NSRect(x: 10, y: 10, width: 200, height: 25))
    prior.stringValue = "previous editor"
    workspace.contentView?.addSubview(prior)
    panel = CorcPanelWindow(contentView: NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 40)))
    panel.foregroundApplication = { [unowned self] in foreground }
    panel.isAppActive = { [unowned self] in foreground == NSRunningApplication.current }
    panel.releaseDockedKey = { [unowned self] _ in
      dockedReleases += 1
      // Resign and close callbacks may request another key release synchronously.
      panel.disallowKey()
    }
    panel.orderOutAndBackIn = { _ in }
    panel.setFrame(NSRect(x: -20_000, y: -20_000, width: 300, height: 40), display: false)
    field = CorcQuestionInput(frame: NSRect(x: 5, y: 5, width: 260, height: 28))
    field.onFocus = { [unowned self] in focused.append($0) }
    field.onChange = { [unowned self] in draft = $0 }
    field.onCompositionChange = { [unowned self] in composition.append($0) }
    field.onSubmit = { [unowned self] text in
      draft = text
      if !acceptsSubmit { return false }
      submitted.append(text)
      draft = ""
      return true
    }
    field.onEscape = { [unowned self] in escapes += 1; panel.disallowKey() }
    panel.contentView?.addSubview(field)
    workspace.addChildWindow(panel, ordered: .above)
    workspace.makeKey()
    XCTAssertTrue(workspace.makeFirstResponder(prior))
    prior.currentEditor()?.selectedRange = NSRange(location: 2, length: 4)
  }

  override func tearDown() async throws {
    (workspace as? ShownWindow)?.shown = false
    panel?.close()
    workspace?.close()
    keys.uninstall()
  }

  private func editing() throws -> NSTextView {
    try XCTUnwrap(field.currentEditor() as? NSTextView)
  }

  private func begin() throws -> NSTextView {
    panel.allowKey()
    XCTAssertTrue(panel.makeFirstResponder(field))
    return try editing()
  }

  private func escapeEvent(keyCode: UInt16 = 53, modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
    try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
      windowNumber: panel.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
      isARepeat: false, keyCode: keyCode))
  }

  private func pressEscape() throws {
    let event = try escapeEvent()
    FakeKeyWindows.whileSending(event) { panel.sendEvent(event) }
  }

  func testDockedFieldEscapeReleasesOnlyOnceToItsOriginalForegroundApp() throws {
    FakeKeyWindows.anotherAppInFront()
    _ = try begin()
    panel.allowKey()
    try pressEscape()
    XCTAssertEqual(escapes, 1)
    XCTAssertEqual(dockedReleases, 1)
    XCTAssertFalse(panel.canBecomeKey)
    XCTAssertFalse(workspace.isKeyWindow)
    panel.disallowKey()
    XCTAssertEqual(dockedReleases, 1)
  }

  func testAnEscapeThatKeepsEditingDoesNotArmTheNextRelease() throws {
    FakeKeyWindows.anotherAppInFront()
    _ = try begin()
    field.onEscape = { [unowned self] in escapes += 1 }
    try pressEscape()
    XCTAssertEqual(escapes, 1)
    XCTAssertTrue(panel.canBecomeKey)
    panel.disallowKey()
    XCTAssertEqual(dockedReleases, 0)
  }

  func testFieldEscapeRestoresThePreviousCorcWindowFirst() throws {
    _ = try begin()
    try pressEscape()
    XCTAssertEqual(escapes, 1)
    XCTAssertEqual(dockedReleases, 0)
    XCTAssertTrue(workspace.isKeyWindow)
    let previousField = try XCTUnwrap(workspace.contentView?.subviews.first as? NSTextField)
    XCTAssertEqual(previousField.currentEditor()?.selectedRange, NSRange(location: 2, length: 4))
  }

  func testChangedMissingOrTerminatedForegroundAndRepeatedAllowDoNotRelease() throws {
    for state in ["changed", "missing", "terminated", "Corc", "unknown at opening"] {
      let original = ForegroundApp()
      foreground = state == "unknown at opening" ? nil : original
      FakeKeyWindows.anotherAppInFront()
      _ = try begin()
      switch state {
      case "changed", "unknown at opening": foreground = ForegroundApp()
      case "missing": foreground = nil
      case "terminated": original.exited = true
      default: foreground = .current
      }
      panel.allowKey()
      try pressEscape()
      XCTAssertEqual(dockedReleases, 0, state)
    }
    XCTAssertEqual(escapes, 5)
  }

  func testPreviousCorcWindowAndMissingOrMinimizedParentDoNotRelease() throws {
    _ = try begin()
    // A closed previous window's weak reference can disappear after the panel took key.
    panel.windowThatHadKey = nil
    try pressEscape()
    XCTAssertEqual(dockedReleases, 0)
    let parent = try XCTUnwrap(workspace as? ShownWindow)
    for state in ["minimized", "hidden", "detached", "additional window"] {
      FakeKeyWindows.anotherAppInFront()
      _ = try begin()
      let other = ShownWindow(contentRect: .zero, styleMask: .titled, backing: .buffered, defer: true)
      other.isReleasedWhenClosed = false
      other.shown = state == "additional window"
      parent.minimized = state == "minimized"
      parent.shown = state != "hidden"
      if state == "detached" { parent.removeChildWindow(panel) }
      try pressEscape()
      XCTAssertEqual(dockedReleases, 0, state)
      parent.shown = true
      parent.minimized = false
      if panel.parent == nil { parent.addChildWindow(panel, ordered: .above) }
      other.shown = false
      other.close()
    }
  }

  func testOnlyPhysicalEscapeInTheOwningEditorCanReleaseDockedKey() throws {
    let cancel = #selector(NSResponder.cancelOperation(_:))
    for state in ["native command", "remapped key", "modified", "composition", "another editor", "blur"] {
      FakeKeyWindows.anotherAppInFront()
      let editor = try begin()
      var commandEditor = editor
      if state != "native command" {
        panel.dispatchedQuestionKey = try escapeEvent(keyCode: state == "remapped key" ? 7 : 53,
          modifiers: state == "modified" ? .shift : [])
      }
      if state == "composition" {
        editor.setMarkedText("é", selectedRange: NSRange(location: 1, length: 0), replacementRange: editor.selectedRange)
      }
      if state == "another editor" { commandEditor = NSTextView() }
      if state == "blur" {
        panel.questionFieldBlurred()
      } else {
        let handled = field.control(field, textView: commandEditor, doCommandBy: cancel)
        XCTAssertEqual(handled, state != "modified" && state != "composition", state)
      }
      if editor.hasMarkedText() { editor.unmarkText() }
      panel.dispatchedQuestionKey = nil
      XCTAssertEqual(dockedReleases, 0, state)
    }
    XCTAssertEqual(escapes, 3)
  }

  func testFirstClickFocusIsReportedBeforeTheFirstEditAndEscapeRestoresSelection() throws {
    // AppKit can install the field editor before the window is key. That alone is not active typing.
    XCTAssertTrue(panel.makeFirstResponder(field))
    XCTAssertEqual(focused, [])
    panel.allowKey()
    XCTAssertEqual(focused, [true], "becoming key reports focus before a character is entered")
    let editor = try editing()
    XCTAssertTrue(editor is CorcQuestionFieldEditor)
    editor.insertText("x", replacementRange: editor.selectedRange)
    XCTAssertEqual(draft, "x")
    XCTAssertEqual(editor.selectedRange, NSRange(location: 1, length: 0))
    editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    XCTAssertEqual(escapes, 1)
    XCTAssertTrue(NSApp.keyWindow === workspace)
    let prior = try XCTUnwrap(workspace.contentView?.subviews.first as? NSTextField)
    XCTAssertEqual(prior.currentEditor()?.selectedRange, NSRange(location: 2, length: 4))
    XCTAssertEqual(focused, [true, false])
  }

  func testEditingCanStartAfterThePanelTakesKey() throws {
    let idle = NSView(frame: NSRect(x: 270, y: 5, width: 20, height: 20))
    panel.contentView?.addSubview(idle)
    XCTAssertTrue(panel.makeFirstResponder(idle))
    panel.allowKey()
    XCTAssertEqual(focused, [], "key alone is not an active edit")
    XCTAssertTrue(panel.makeFirstResponder(field))
    XCTAssertNotNil(field.currentEditor())
    XCTAssertEqual(focused, [true], "starting the edit reports focus without waiting for a character")
  }

  func testUpdatePreservesLiveEditAndOnlySuccessfulSubmitClearsIt() throws {
    let editor = try begin()
    editor.insertText("draft", replacementRange: editor.selectedRange)
    editor.selectedRange = NSRange(location: 2, length: 2)
    field.synchronize(draft: "older update")
    XCTAssertEqual(editor.string, "draft")
    XCTAssertEqual(editor.selectedRange, NSRange(location: 2, length: 2))
    acceptsSubmit = false
    editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    XCTAssertEqual(editor.string, "draft")
    XCTAssertEqual(submitted, [])
    acceptsSubmit = true
    editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    XCTAssertEqual(submitted, ["draft"])
    XCTAssertEqual(editor.string, "")
    XCTAssertEqual(field.stringValue, "")
    XCTAssertEqual(draft, "")
    XCTAssertEqual(editor.selectedRange, NSRange(location: 0, length: 0))
  }

  func testMarkedCandidateReturnCommitsBeforeSeparateSubmit() throws {
    let editor = try begin()
    editor.setMarkedText("é", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: 0, length: 0))
    XCTAssertTrue(editor.hasMarkedText())
    XCTAssertEqual(composition.last, true)
    XCTAssertEqual(draft, "", "marked text never enters the committed draft")
    XCTAssertEqual(submitted, [])
    editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    XCTAssertEqual(submitted, [], "candidate Return does not send a question")
    XCTAssertFalse(editor.hasMarkedText())
    XCTAssertEqual(editor.string, "é")
    XCTAssertEqual(composition.last, false)
    XCTAssertEqual(draft, "é", "the committed candidate enters the draft")
    editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    XCTAssertEqual(submitted, ["é"])
  }

  func testMarkedOnlyEditSurvivesKeyLossWithoutSubmitting() throws {
    let editor = try begin()
    editor.setMarkedText("é", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: 0, length: 0))
    XCTAssertEqual(composition.last, true)
    XCTAssertEqual(draft, "")
    workspace.makeKey()
    XCTAssertEqual(submitted, [])
    XCTAssertTrue(composition.last == true || !draft.isEmpty,
      "key loss leaves either the pending composition or its committed draft visible to the close rule")
    XCTAssertEqual(field.stringValue, "é", "the question part can stay open with its native editor text")
  }

  func testRejectedSubmitKeepsSameDraftUndo() throws {
    let editor = try begin()
    editor.insertText("first", replacementRange: editor.selectedRange)
    editor.insertText(" second", replacementRange: editor.selectedRange)
    acceptsSubmit = false
    editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    XCTAssertEqual(editor.string, "first second")
    editor.undoManager?.undo()
    XCTAssertNotEqual(editor.string, "first second", "rejection preserves native undo for this draft")
    XCTAssertEqual(submitted, [])
  }

  func testAcceptedSubmitStartsFreshUndoHistoryInTheSameFieldEditor() throws {
    let editor = try begin()
    editor.insertText("sent question", replacementRange: editor.selectedRange)
    editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    XCTAssertEqual(submitted, ["sent question"])
    XCTAssertEqual(editor.string, "")
    XCTAssertFalse(editor.undoManager?.canUndo ?? true, "the sent question is no longer undoable")
    editor.insertText("new question", replacementRange: editor.selectedRange)
    XCTAssertTrue(field.currentEditor() === editor)
    editor.undoManager?.undo()
    XCTAssertEqual(editor.string, "", "Undo affects only the new draft")
    XCTAssertEqual(draft, "")
    XCTAssertEqual(submitted, ["sent question"])
  }

  func testPrivatePasteboardUndoAndNativeAccessibility() throws {
    let editor = try begin()
    XCTAssertEqual(field.accessibilityRole(), .textField)
    XCTAssertEqual(field.accessibilityLabel(), CorcQuestionInput.prompt)
    XCTAssertEqual(field.contentType, CorcQuestionField.contentType)
    XCTAssertTrue(field.isEditable && field.isSelectable)
    XCTAssertTrue(editor.isFieldEditor)
    XCTAssertFalse(editor.isRichText)
    XCTAssertTrue(editor.allowsUndo)
    let pasteboard = NSPasteboard(name: NSPasteboard.Name("local.corc.question-test.\(UUID().uuidString)"))
    defer { pasteboard.releaseGlobally() }
    pasteboard.clearContents()
    pasteboard.setString("pasted words", forType: .string)
    XCTAssertTrue(editor.readSelection(from: pasteboard, type: .string))
    XCTAssertEqual(editor.string, "pasted words")
    XCTAssertEqual(draft, "pasted words")
    editor.undoManager?.undo()
    XCTAssertEqual(editor.string, "")
    XCTAssertEqual(draft, "")
  }

  func testOrderingRuleIsScopedToDockedQuestionFieldAndEditor() throws {
    let editor = try begin()
    let event = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [],
      timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
    XCTAssertTrue(field.shouldDelayWindowOrdering(for: event))
    XCTAssertTrue(editor.shouldDelayWindowOrdering(for: event))
    workspace.removeChildWindow(panel)
    panel.apply(.floating(onTop: false))
    XCTAssertFalse(field.shouldDelayWindowOrdering(for: event))
    XCTAssertFalse(editor.shouldDelayWindowOrdering(for: event))
    panel.apply(.floating(onTop: true))
    XCTAssertEqual(panel.level, .floating)
  }
}
