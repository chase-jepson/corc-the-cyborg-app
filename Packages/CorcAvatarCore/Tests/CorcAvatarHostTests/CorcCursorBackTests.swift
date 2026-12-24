import AppKit
import SwiftUI
import XCTest

@testable import CorcAvatarHost

@Observable
@MainActor
private final class FieldModel {
  var isOpen = false
  var draft = ""
}

/// The question part in U3's shape: the field shows while the part is open; Escape closes it.
private struct QuestionPart: View {
  @Bindable var model: FieldModel
  let onEscape: () -> Void

  var body: some View {
    if model.isOpen {
      TextField("Ask Corc a question", text: $model.draft)
        .frame(width: 200, height: 24)
        .onExitCommand { onEscape() }
    }
  }
}

/// Settings ▸ General's shell field in its shape: a grouped Form and a focus state.
private struct SettingsField: View {
  @Bindable var model: FieldModel
  @FocusState private var isFocused: Bool

  var body: some View {
    Form {
      TextField("Default shell program", text: $model.draft, prompt: Text(verbatim: "zsh")).focused($isFocused)
    }
    .formStyle(.grouped)
    .frame(width: 400, height: 120)
  }
}

/// KVO calls back on the main thread here; the count is read there.
private final class Counter: @unchecked Sendable {
  var value = 0
}

/// KVO hands its window over off the main actor's view; the tests run it on the main thread.
private struct Unchecked<Value>: @unchecked Sendable {
  let value: Value
}

/// A window never ordered in that says it is on screen, so key goes back to it (`CorcPanelWindow.handsKeyBack`).
private final class ShownWindow: NSWindow {
  var isShown = false
  override var isVisible: Bool { isShown }
}

/// R2 (Q1 (d2)): Settings had key with its cursor in the shell field; a click on Corc opened the question field;
/// Esc gave key back to Settings with NO field focused. The cause, reproduced here: when the question field (a
/// SwiftUI field in the panel) takes the cursor, SwiftUI ends the edit of the SwiftUI field in the other window,
/// whose first responder becomes the window itself. A SwiftUI field in a window with no other field taking the
/// cursor keeps its edit across the key moves; an AppKit field keeps it too. The panel now remembers the field and
/// its caret when it takes key, and gives the cursor back with key, only when the window lost it. Key moves are faked
/// (`FakeKeyWindows`); first responders, SwiftUI and key events are real. No window is ordered in.
@MainActor
final class CorcCursorBackTests: XCTestCase {
  private let keys = FakeKeyWindows()
  private let question = FieldModel()
  private let shell = FieldModel()
  private var host: CorcBubbleHostingView!
  private var measure: CorcBubbleMeasure!
  private var content: CorcPanelContentView!
  private var panel: CorcPanelWindow!
  private var settings: ShownWindow!

  override func setUp() async throws {
    _ = NSApplication.shared
    keys.install()
    host = CorcBubbleHostingView(bubble: AnyView(QuestionPart(model: question) { [unowned self] in close() }))
    measure = CorcBubbleMeasure(host: host)
    content = CorcPanelContentView(avatarView: NSView(), bubbleView: host, avatarHeight: 100)
    measure.content = content
    panel = CorcPanelWindow(contentView: content)
    panel.setFrame(CGRect(origin: CGPoint(x: -30_000, y: -30_000), size: content.preferredSize), display: false)
    measure.onMeasured = { [unowned self] in
      panel.setFrame(CGRect(origin: panel.frame.origin, size: content.preferredSize), display: false)
    }
    measure.isPanelShown = { _ in true }
    panel.isAppActive = { true }
    panel.orderOutAndBackIn = { _ in XCTFail("no out and back in: Settings takes key back") }
    // The App's glue in its shape (`CorcBubbleService.avatarClicked`, `CorcPanelService.avatarClicked`): a click
    // opens a closed part and closes an empty open one, then asks for the cursor while the part is open.
    content.interaction.onClick = { [unowned self] in
      if !question.isOpen {
        question.isOpen = true
        measure.schedule()
      } else if question.draft.isEmpty {
        close()
      }
      measure.focusTextInput(question.isOpen)
    }

    shell.draft = "zsh"
    settings = ShownWindow(
      contentRect: CGRect(x: -20_000, y: -20_000, width: 400, height: 120), styleMask: [.titled], backing: .buffered,
      defer: true)
    settings.isReleasedWhenClosed = false
    // The hosting view sits in a plain container, so a test can add an AppKit view beside it.
    let container = NSView(frame: CGRect(x: 0, y: 0, width: 400, height: 160))
    let hosting = NSHostingView(rootView: SettingsField(model: shell))
    hosting.frame = CGRect(x: 0, y: 40, width: 400, height: 120)
    container.addSubview(hosting)
    settings.contentView = container
    container.layoutSubtreeIfNeeded()
    settings.isShown = true
    settings.makeKey()
    let field = try XCTUnwrap(shellField)
    XCTAssertTrue(settings.makeFirstResponder(field))
    spin(upTo: 1) { isCursorInShellField }
    try XCTUnwrap(field.currentEditor()).selectedRange = NSRange(location: 2, length: 0)
  }

  override func tearDown() async throws {
    panel?.close()
    settings?.isShown = false
    settings?.close()
    let dropped = FakeKeyWindows.swallowedKeys.map { "\($0.key?.keyCode ?? 0) at \($0.responder)" }
    XCTAssertEqual(dropped, [], "a key nothing took (the app would beep)")
    keys.uninstall()
  }

  // MARK: Helpers

  /// A close: the part goes and the flow gives key back (`CorcQuestionFlow.close` → `resignKeyFocus`).
  private func close() {
    question.isOpen = false
    measure.schedule()
    panel.disallowKey()
  }

  private func spin(upTo seconds: Double, until condition: () -> Bool) {
    let deadline = Date().addingTimeInterval(seconds)
    while !condition(), Date() < deadline {
      RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    }
  }

  private static func firstField(in view: NSView) -> NSTextField? {
    if let field = view as? NSTextField, field.isEditable { return field }
    return view.subviews.lazy.compactMap { firstField(in: $0) }.first
  }

  private var shellField: NSTextField? { settings.contentView.flatMap(Self.firstField) }

  private var isCursorInShellField: Bool {
    guard let editor = shellField?.currentEditor() else { return false }
    return settings.firstResponder === editor
  }

  private var isCursorInQuestionField: Bool {
    guard let editor = (panel.bubbleTextInput() as? NSTextField)?.currentEditor() else { return false }
    return panel.firstResponder === editor
  }

  private func clickCorc() throws {
    for (type, pressure) in [(NSEvent.EventType.leftMouseDown, Float(1)), (.leftMouseUp, 0)] {
      let event = try XCTUnwrap(
        NSEvent.mouseEvent(
          with: type, location: CGPoint(x: 10, y: 10), modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
          eventNumber: 0, clickCount: 1, pressure: pressure))
      if type == .leftMouseDown { content.interaction.mouseDown(with: event) } else { content.interaction.mouseUp(with: event) }
    }
  }

  /// Click on Corc: the panel takes key and the cursor goes into the question field.
  private func clickCorcAndWaitForTheQuestionField() throws {
    try clickCorc()
    spin(upTo: 3) { panel.isKeyWindow && isCursorInQuestionField }
    XCTAssertTrue(isCursorInQuestionField, "the click put the cursor in the question field")
    XCTAssertTrue(panel.windowThatHadKey === settings)
  }

  private func pressEscapeInThePanel() throws {
    let escape = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber, context: nil,
        characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
    FakeKeyWindows.whileSending(escape) { panel.sendEvent(escape) }
    spin(upTo: 1) { !question.isOpen }
    XCTAssertFalse(question.isOpen, "Escape closed the question field")
    XCTAssertTrue(NSApp.keyWindow === settings, "key went back to Settings")
  }

  // MARK: The cursor goes back

  /// The loss Q1 saw, as SwiftUI makes it: the question field took the cursor, and Settings has no field focused.
  private func assertSettingsLostItsCursor(line: UInt = #line) {
    spin(upTo: 1) { settings.firstResponder === settings }
    XCTAssertTrue(settings.firstResponder === settings, "SwiftUI ended the Settings edit", line: line)
  }

  /// ⟲ Esc gives key back to Settings AND its cursor, where it was.
  func testEscapeGivesSettingsItsCursorBackWhereItWas() throws {
    try clickCorcAndWaitForTheQuestionField()
    XCTAssertTrue(panel.inputThatHadCursor === shellField, "the panel remembers the field, not its editor")
    assertSettingsLostItsCursor()
    try pressEscapeInThePanel()
    XCTAssertTrue(isCursorInShellField, "the cursor is back in the shell field")
    XCTAssertEqual(shellField?.currentEditor()?.selectedRange, NSRange(location: 2, length: 0), "where it was")
    XCTAssertEqual(shell.draft, "zsh", "nothing typed or selected away")
  }

  /// ⟲ The second click, which closes the empty part, gives it back the same way.
  func testTheSecondClickGivesSettingsItsCursorBack() throws {
    try clickCorcAndWaitForTheQuestionField()
    assertSettingsLostItsCursor()
    try clickCorc()
    spin(upTo: 1) { !question.isOpen }
    XCTAssertFalse(question.isOpen, "the second click closed the part")
    XCTAssertTrue(NSApp.keyWindow === settings)
    XCTAssertTrue(isCursorInShellField, "the cursor is back in the shell field")
    XCTAssertEqual(shellField?.currentEditor()?.selectedRange, NSRange(location: 2, length: 0))
  }

  /// ⟲ A cursor the window kept (an AppKit field, as Q1's Find bar) is left as it is: no first responder change at
  /// all, the same edit, the same caret.
  func testACursorTheWindowKeptIsLeftAlone() throws {
    let find = NSTextField(string: "needle")
    find.frame = CGRect(x: 0, y: 0, width: 200, height: 24)
    settings.contentView?.addSubview(find)
    XCTAssertTrue(settings.makeFirstResponder(find))
    let editor = try XCTUnwrap(find.currentEditor())
    editor.selectedRange = NSRange(location: 3, length: 0)
    try clickCorcAndWaitForTheQuestionField()
    XCTAssertTrue(panel.inputThatHadCursor === find)
    XCTAssertTrue(settings.firstResponder === editor, "an AppKit field keeps its edit")
    let others = Counter()
    let target = Unchecked(value: editor)
    let observation = settings.observe(\.firstResponder, options: [.new]) { window, _ in
      let window = Unchecked(value: window)
      // AppKit sends the change on a key move too, with the same value: count only another first responder.
      MainActor.assumeIsolated {
        if window.value.firstResponder !== target.value { others.value += 1 }
      }
    }
    defer { observation.invalidate() }
    try pressEscapeInThePanel()
    XCTAssertEqual(others.value, 0, "Settings' cursor left the edit and came back")
    XCTAssertTrue(settings.firstResponder === editor, "the same edit goes on")
    XCTAssertEqual(editor.selectedRange, NSRange(location: 3, length: 0))
  }

  /// ⟲ A cursor that moved to another view while the panel was key stays there.
  func testACursorThatMovedToAnotherViewStaysThere() throws {
    let other = NSTextView(frame: CGRect(x: 0, y: 0, width: 100, height: 20))
    settings.contentView?.addSubview(other)
    try clickCorcAndWaitForTheQuestionField()
    XCTAssertTrue(settings.makeFirstResponder(other))
    try pressEscapeInThePanel()
    XCTAssertTrue(settings.firstResponder === other, "the cursor stays where it moved")
  }

  /// ⟲ Key leaving the panel by a click elsewhere forgets the field: nothing is given back later.
  func testKeyLeavingThePanelForgetsTheField() throws {
    try clickCorcAndWaitForTheQuestionField()
    settings.makeKey()
    XCTAssertNil(panel.inputThatHadCursor)
  }

  // MARK: The rule

  /// ⟲ What the panel remembers of a first responder: a field editor stands for its field, an editable text view for
  /// itself; anything else for nothing.
  func testTheCursorOfAFirstResponder() throws {
    let field = try XCTUnwrap(shellField)
    let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
    XCTAssertTrue(CorcPanelWindow.cursor(of: editor)?.input === field)
    XCTAssertEqual(CorcPanelWindow.cursor(of: editor)?.selection, NSRange(location: 2, length: 0))
    let text = NSTextView()
    XCTAssertTrue(CorcPanelWindow.cursor(of: text)?.input === text)
    text.isEditable = false
    XCTAssertNil(CorcPanelWindow.cursor(of: text))
    XCTAssertNil(CorcPanelWindow.cursor(of: NSView()))
    XCTAssertNil(CorcPanelWindow.cursor(of: settings))
    XCTAssertNil(CorcPanelWindow.cursor(of: nil))
  }

  /// ⟲ The cursor goes back only to an input still in that window, shown and able to take text, and only when the
  /// window lost its cursor: nothing, the window itself or a view around the input has it.
  func testWhenTheCursorGoesBack() throws {
    let field = try XCTUnwrap(shellField)
    let around = try XCTUnwrap(field.superview)
    let elsewhere = NSTextView()
    settings.contentView?.addSubview(elsewhere)
    func rule(_ responder: NSResponder?, _ input: NSView? = nil) -> Bool {
      CorcPanelWindow.givesCursorBack(firstResponder: responder, window: settings, input: input ?? field)
    }
    XCTAssertTrue(rule(nil), "nothing has the cursor")
    XCTAssertTrue(rule(settings), "the window has it")
    XCTAssertTrue(rule(around), "a view around the field has it")
    XCTAssertTrue(rule(settings.contentView?.subviews.first), "the hosting view has it")
    XCTAssertFalse(rule(elsewhere), "it moved to another view")
    XCTAssertFalse(rule(field), "the field has it")
    XCTAssertFalse(rule(field.currentEditor()), "the field's editor has it")
    field.isEnabled = false
    XCTAssertFalse(rule(nil), "a field that can't take text")
    field.isEnabled = true
    field.isHidden = true
    XCTAssertFalse(rule(nil), "a hidden field")
    field.isHidden = false
    XCTAssertFalse(rule(nil, NSTextField(string: "")), "a field in no window")
  }
}
