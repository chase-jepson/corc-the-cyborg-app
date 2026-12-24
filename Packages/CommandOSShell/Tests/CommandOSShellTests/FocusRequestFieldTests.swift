import AppKit
import SwiftUI
import XCTest

@testable import CommandOSShell

/// The Find bar's keyboard behavior through AppKit (`FindBar`, `FocusRequestField`): each ⌘F puts
/// typing in its field, ⌘F again selects the query, Esc belongs to the bar, and closing hands focus to
/// the text. An editor pane in an off-screen window that is never shown: the session buttons and a
/// terminal above, the bar, then the editor's text.
///
/// These pin the AppKit focus path. They cannot reproduce QA pass 7 BUG-A (⌘F left typing on a
/// button, Full Keyboard Access on): that needs a real key window on screen. The old SwiftUI
/// `@FocusState` bar passes this harness too (review, 2026-10-02); BUG-A stays open until the headed
/// check.
@MainActor
final class FocusRequestFieldTests: XCTestCase {
  @MainActor
  @Observable
  final class Bar {
    var isShown = false
    var query = ""
    var hasMatches = false
    var submits = 0
    var closes = 0
    var caret: NSColor?
    let focus = FocusRequest()
    /// What the app's `closeFind()` does: hand on focus in the bar, then hide it.
    @ObservationIgnored var close: () -> Void = {}
    /// The first responder when the bar was hidden: focus is handed on while the bar is still there.
    /// (After it goes, SwiftUI moves focus left on one of its buttons by itself, so the end state alone
    /// proves nothing about the hand-off.)
    @ObservationIgnored var focusAtHide: NSResponder?
  }

  /// The editor's text view, as `CodeEditorView` hosts it.
  struct Editor: NSViewRepresentable {
    let scroll: NSScrollView

    func makeNSView(context: Context) -> NSScrollView { scroll }
    func updateNSView(_ scroll: NSScrollView, context: Context) {}
  }

  /// A stand-in for SwiftTerm's view: takes focus and keeps every key it is sent.
  final class Terminal: NSView {
    var keys: [String] = []
    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with event: NSEvent) { keys.append(event.characters ?? "") }
  }

  struct TerminalHost: NSViewRepresentable {
    let terminal: Terminal

    func makeNSView(context: Context) -> Terminal { terminal }
    func updateNSView(_ terminal: Terminal, context: Context) {}
  }

  /// The editor pane's order: the session buttons and a terminal above, the Find bar, then the text.
  struct Pane: View {
    var bar: Bar
    let terminal: Terminal
    let editor: NSScrollView

    var body: some View {
      VStack(spacing: 0) {
        HStack {
          Button("New Shell") {}
          Button("New Agent") {}
        }
        TerminalHost(terminal: terminal)
          .frame(height: 160)
        if bar.isShown {
          FindBar(
            query: Binding(get: { bar.query }, set: { bar.query = $0 }), focus: bar.focus, summary: "",
            hasMatches: bar.hasMatches, summaryFont: .caption, caretColor: bar.caret,
            onNext: { bar.submits += 1 }, onPrevious: {}, onClose: { bar.closes += 1; bar.close() })
        }
        Editor(scroll: editor)
      }
    }
  }

  /// Every first responder the window had, in order, since `watch()`.
  final class Seen: @unchecked Sendable {
    var responders: [NSResponder?] = []
  }

  private var window: NSWindow!
  private var bar: Bar!
  private var text: NSTextView!
  private var terminal: Terminal!
  private let seen = Seen()
  private var observation: NSKeyValueObservation?

  override func setUp() async throws {
    try await super.setUp()
    _ = NSApplication.shared
    // The QA Mac has Full Keyboard Access on (buttons take focus); it cannot be set per process, so
    // this runs with the Mac's own setting.
    print("Full Keyboard Access: \(NSApp.isFullKeyboardAccessEnabled)")
    let scroll = NSTextView.scrollableTextView()
    text = scroll.documentView as? NSTextView
    text.string = "big line 001 the quick brown fox\n"
    bar = Bar()
    terminal = Terminal()
    let frame = NSRect(x: -10_000, y: -10_000, width: 900, height: 600)
    window = QuietWindow(contentRect: frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentViewController = NSHostingController(rootView: Pane(bar: bar, terminal: terminal, editor: scroll))
    bar.close = { [unowned self] in
      KeyboardFocusReturn.apply(in: window, editor: text, sessionPane: nil, after: .barClosing(bar.focus.bar))
      bar.focusAtHide = window.firstResponder
      bar.isShown = false
    }
    window.setFrame(frame, display: false)
    settle()
    XCTAssertTrue(window.makeFirstResponder(text))
  }

  override func tearDown() async throws {
    observation?.invalidate()
    window.close()
    window = nil
    try await super.tearDown()
  }

  /// A fixed number of short run-loop turns: SwiftUI builds the bar and AppKit lays it out.
  private func settle() {
    for _ in 0..<20 {
      window.layoutIfNeeded()
      RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
    }
  }

  private func watch() {
    let seen = seen
    seen.responders = []
    observation = window.observe(\.firstResponder, options: [.new]) { window, _ in
      MainActor.assumeIsolated { seen.responders.append(window.firstResponder) }
    }
  }

  /// A button (with Full Keyboard Access, SwiftUI's key-view stand-in for one) had focus since `watch()`.
  private var aButtonHadFocus: Bool {
    seen.responders.contains { $0 is NSButton || "\(type(of: $0 as Any))".contains("KeyViewProxy") }
  }

  private var field: NSTextField? {
    bar.focus.field as? NSTextField
  }

  /// The field the window's shared field editor is editing, while that editor has focus.
  private var fieldBeingTypedIn: NSView? {
    KeyboardFocusReturn.field(editedBy: window.firstResponder)
  }

  /// ⌘F: the bar shows and its field is asked for focus.
  private func find() {
    bar.isShown = true
    bar.focus.ask()
    settle()
  }

  private func typeInFocus(_ string: String) {
    let editor = window.firstResponder as? NSTextView
    editor?.insertText(string, replacementRange: NSRange(location: NSNotFound, length: 0))
    settle()
  }

  // MARK: - ⌘F

  /// ⌘F puts typing in the field through AppKit, and no button takes focus on the way. This pins the
  /// AppKit path; it does not reproduce BUG-A (see the type's comment).
  func testFindPutsTypingInTheFieldNotOnAButton() throws {
    watch()

    find()

    XCTAssertNotNil(field)
    XCTAssertTrue(fieldBeingTypedIn === field, "typing is not in the Find field: \(String(describing: window.firstResponder))")
    XCTAssertFalse(seen.responders.isEmpty, "the watch saw no focus change")
    XCTAssertFalse(aButtonHadFocus, "a button had focus")
  }

  func testTypedTextIsTheQuery() {
    find()

    typeInFocus("brown")

    XCTAssertEqual(bar.query, "brown")
    XCTAssertEqual(field?.stringValue, "brown")
  }

  /// ⌘F with the bar open and typing in its field: the query is selected, so the next key replaces it,
  /// and the edit is never restarted (the bar stays, the field keeps focus).
  func testFindAgainWhileTypingSelectsTheQuery() throws {
    find()
    typeInFocus("brown")
    let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
    XCTAssertEqual(editor.selectedRange(), NSRange(location: 5, length: 0))
    watch()

    bar.focus.ask()
    settle()

    XCTAssertTrue(window.firstResponder === editor, "the edit was restarted")
    XCTAssertTrue(seen.responders.isEmpty, "focus moved: \(seen.responders.map { String(describing: $0) })")
    XCTAssertEqual(editor.selectedRange(), NSRange(location: 0, length: 5))
    XCTAssertTrue(bar.isShown)
  }

  /// ⌘F with the bar open while typing in the text: typing goes back to the field, query selected.
  func testFindAgainFromTheTextGoesBackToTheField() throws {
    find()
    typeInFocus("brown")
    XCTAssertTrue(window.makeFirstResponder(text))
    watch()

    bar.focus.ask()
    settle()

    XCTAssertTrue(fieldBeingTypedIn === field)
    let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
    XCTAssertEqual(editor.selectedRange(), NSRange(location: 0, length: 5))
    XCTAssertFalse(aButtonHadFocus, "a button had focus")
  }

  /// The bar shown again with no new ⌘F (a tab or project shown again) leaves typing where it is.
  func testABarShownAgainTakesNoFocusForADoneAsk() {
    find()
    XCTAssertTrue(window.makeFirstResponder(text))
    bar.isShown = false
    settle()

    bar.isShown = true
    settle()

    XCTAssertTrue(window.firstResponder === text)
  }

  /// ⌘F before the bar is built: the field takes focus as soon as it is in the window.
  func testAnAskWaitsForTheField() {
    bar.focus.ask()
    settle()
    XCTAssertTrue(window.firstResponder === text)

    bar.isShown = true
    settle()

    XCTAssertNotNil(field)
    XCTAssertTrue(fieldBeingTypedIn === field)
  }

  /// Return goes to the next match and keeps typing in the field; Esc closes the bar once (the
  /// field's own Esc, not the bar's as well) and typing goes to the text.
  func testReturnSubmitsAndEscInTheFieldCloses() throws {
    find()
    let editor = try XCTUnwrap(window.firstResponder as? NSTextView)

    editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    XCTAssertEqual(bar.submits, 1)
    XCTAssertTrue(fieldBeingTypedIn === field, "Return ended the edit")

    window.sendEvent(escape)
    settle()

    XCTAssertEqual(bar.closes, 1)
    XCTAssertFalse(bar.isShown)
    XCTAssertTrue(bar.focusAtHide === text, "typing was not handed on before the bar went")
    XCTAssertTrue(window.firstResponder === text)
  }

  /// A named theme's tint draws the caret, as in a SwiftUI text field; the window's shared field editor
  /// gets its own caret color back when typing leaves the field.
  func testTheCaretTakesTheThemeTintAndGivesItBack() throws {
    bar.caret = .systemOrange
    find()
    let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
    XCTAssertTrue(fieldBeingTypedIn === field)
    XCTAssertEqual(editor.insertionPointColor, .systemOrange)

    XCTAssertTrue(window.makeFirstResponder(text))

    XCTAssertNotEqual(editor.insertionPointColor, .systemOrange, "the shared field editor kept the theme's caret")
    XCTAssertEqual(editor.insertionPointColor, NSTextView().insertionPointColor)
  }

  // MARK: - Esc and ×

  /// A key as it reaches the window.
  private func key(_ characters: String, code: UInt16) -> NSEvent {
    NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
      windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters,
      isARepeat: false, keyCode: code)!
  }

  private var escape: NSEvent { key("\u{1b}", code: 53) }

  /// Tab from the field: with Full Keyboard Access, the next of the bar's buttons takes focus.
  private func tabToABarButton() throws -> NSView {
    window.sendEvent(key("\t", code: 48))
    settle()
    let barArea = try XCTUnwrap(bar.focus.bar)
    let button = try XCTUnwrap(window.firstResponder as? NSView)
    XCTAssertNil(fieldBeingTypedIn, "Tab stayed in the field")
    XCTAssertTrue(KeyboardFocusReturn.isIn(barArea, button), "Tab left the bar: \(button)")
    return button
  }

  /// Review INFO (2026-10-02): a window-wide Esc on × took the key before a focused terminal saw it,
  /// so Esc could not interrupt an agent while the bar was open. Nothing in the window claims Esc as a
  /// key equivalent: the terminal gets it, and the bar stays open. (Esc in the editor's text closes the
  /// bar from the text view's delegate: `EditorEscapeKeyTests`. This harness's text has no such
  /// delegate, so here it only shows that no window-wide key took the Esc.)
  func testEscElsewhereReachesThatViewAndLeavesTheBarOpen() {
    find()
    XCTAssertTrue(window.makeFirstResponder(terminal))

    XCTAssertFalse(window.performKeyEquivalent(with: escape), "something in the window claims Esc")
    window.sendEvent(escape)
    settle()

    XCTAssertEqual(terminal.keys, ["\u{1b}"], "the terminal did not get Esc")
    XCTAssertTrue(bar.isShown)
    XCTAssertEqual(bar.closes, 0)

    XCTAssertTrue(window.makeFirstResponder(text))
    window.sendEvent(escape)
    settle()

    XCTAssertTrue(bar.isShown, "a window-wide key closed the bar on Esc in the text")
    XCTAssertEqual(bar.closes, 0)
  }

  /// Review LOW (2026-10-02): with Full Keyboard Access, Tab from the field to one of the bar's buttons,
  /// then Esc: the bar closes and focus goes to the text — it was left on the window.
  func testEscOnABarButtonClosesAndFocusGoesToTheText() throws {
    try XCTSkipUnless(NSApp.isFullKeyboardAccessEnabled, "Tab reaches buttons only with Full Keyboard Access")
    bar.hasMatches = true
    find()
    _ = try tabToABarButton()

    window.sendEvent(escape)
    settle()

    XCTAssertEqual(bar.closes, 1)
    XCTAssertFalse(bar.isShown)
    XCTAssertTrue(bar.focusAtHide === text, "focus was left on the button: \(String(describing: bar.focusAtHide))")
    XCTAssertTrue(window.firstResponder === text, "focus: \(String(describing: window.firstResponder))")
  }

  /// × pressed with a bar button focused (Full Keyboard Access): focus goes to the text.
  func testClosingFromABarButtonHandsFocusToTheText() throws {
    try XCTSkipUnless(NSApp.isFullKeyboardAccessEnabled, "Tab reaches buttons only with Full Keyboard Access")
    bar.hasMatches = true
    find()
    _ = try tabToABarButton()

    bar.close()
    settle()

    XCTAssertTrue(bar.focusAtHide === text, "focus was left on the button: \(String(describing: bar.focusAtHide))")
    XCTAssertTrue(window.firstResponder === text)
  }

  /// Esc or × with typing in the field: typing goes to the editor's text before the bar goes, never to
  /// a button. (Leaving a field always passes the window for a moment, inside AppKit.)
  func testClosingHandsTypingToTheText() {
    find()
    typeInFocus("brown")
    watch()

    bar.close()
    settle()

    XCTAssertTrue(bar.focusAtHide === text, "typing was not handed on before the bar went")
    XCTAssertTrue(window.firstResponder === text)
    XCTAssertFalse(aButtonHadFocus, "a button had focus")
  }

  /// × clicked while typing in the text: typing stays there and the caret does not move.
  func testClosingLeavesTypingElsewhereAlone() {
    find()
    XCTAssertTrue(window.makeFirstResponder(text))
    text.setSelectedRange(NSRange(location: 4, length: 0))

    bar.close()
    settle()

    XCTAssertTrue(window.firstResponder === text)
    XCTAssertEqual(text.selectedRange(), NSRange(location: 4, length: 0), "the caret moved")
  }
}
