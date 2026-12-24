import AppKit
import SwiftUI
import XCTest

@testable import CommandOSShell

/// Settings ▸ Agents' Custom model field (review nit, 2026-10-02): picking Custom puts typing in the
/// SwiftUI text field that appears, moved there by AppKit (`FocusRequestTarget`). A grouped form in an
/// off-screen window that is never shown, laid out as Settings is: a Claude model field, then a Codex
/// one shown only for Custom.
///
/// These pin the AppKit path. Like `FocusRequestFieldTests`, they cannot reproduce a SwiftUI focus
/// request that lands on another responder: that needs a key window on screen. QA pass 9 BUG-6 (once in
/// six, typing stayed on the Settings window after Custom) did not reproduce off screen either; the
/// hold tests stand in for what can take focus away — the window itself left holding it, or the row
/// built again — and pin that the user's own move is never undone.
@MainActor
final class FocusRequestTargetTests: XCTestCase {
  enum Field: Hashable {
    case claude
    case codex
  }

  @MainActor
  @Observable
  final class Settings {
    var isCustom = false
    var claude = "claude-value"
    var codex = "codex-value"
    var late = "late-value"
    /// What the form's `@FocusState` says, as Settings reads it to save a field it leaves.
    var focused: Field?
    /// Moves to build the Codex field again, as a form may build a row again.
    var codexBuild = 0
    /// The field behind `lateFocus`'s target shows only once this is set.
    var showsLateField = false
    let codexFocus = FocusRequest()
    /// Asks for a target behind a label: no text field there.
    let labelFocus = FocusRequest()
    /// Asks for a target whose field shows up later.
    let lateFocus = FocusRequest()
  }

  struct AgentsForm: View {
    var settings: Settings
    @FocusState private var focused: Field?

    var body: some View {
      Form {
        TextField("Claude model name", text: Binding(get: { settings.claude }, set: { settings.claude = $0 }))
          .focused($focused, equals: .claude)
        if settings.isCustom {
          TextField(
            "Codex model name", text: Binding(get: { settings.codex }, set: { settings.codex = $0 }),
            prompt: Text("gpt-6-sol")
          )
          .focused($focused, equals: .codex)
          .focusTarget(settings.codexFocus)
          .id(settings.codexBuild)
        }
        Text("Not a field")
          .focusTarget(settings.labelFocus)
        ZStack {
          if settings.showsLateField {
            TextField("Late", text: Binding(get: { settings.late }, set: { settings.late = $0 }))
          }
          Color.clear
            .frame(height: 22)
            .focusTarget(settings.lateFocus)
        }
      }
      .formStyle(.grouped)
      .onChange(of: focused) { _, now in settings.focused = now }
    }
  }

  private var window: NSWindow!
  private var settings: Settings!

  override func setUp() async throws {
    try await super.setUp()
    _ = NSApplication.shared
    let frame = NSRect(x: -10_000, y: -10_000, width: 600, height: 400)
    window = NSWindow(contentRect: frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    settings = Settings()
    window.contentViewController = NSHostingController(rootView: AgentsForm(settings: settings))
    window.setFrame(frame, display: false)
    settle()
  }

  override func tearDown() async throws {
    window.close()
    window = nil
    try await super.tearDown()
  }

  /// A fixed number of short run-loop turns: SwiftUI builds the row, AppKit lays it out, and a waiting
  /// ask gets its turns.
  private func settle(turns: Int = 30) {
    for _ in 0..<turns {
      window.layoutIfNeeded()
      RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
    }
  }

  /// Short run-loop turns until `seconds` have passed.
  private func wait(seconds: TimeInterval) {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
      window.layoutIfNeeded()
      RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
    }
  }

  /// The window's text field showing `value`.
  private func field(showing value: String) -> NSTextField? {
    var queue = [window.contentView].compactMap { $0 }
    while let view = queue.popLast() {
      queue.append(contentsOf: view.subviews)
      if let field = view as? NSTextField, field.isEditable, field.stringValue == value { return field }
    }
    return nil
  }

  private var fieldBeingTypedIn: NSView? {
    KeyboardFocusReturn.field(editedBy: window.firstResponder)
  }

  /// What picking Custom does: the field shows and is asked for focus in the same change.
  private func pickCustom() {
    settings.isCustom = true
    settings.codexFocus.ask()
    settle()
  }

  /// ⟲ Picking Custom puts typing in the Codex field, and the form's `@FocusState` follows, so leaving
  /// the field still saves it.
  func testPickingCustomPutsTypingInTheNewField() throws {
    pickCustom()

    let codex = try XCTUnwrap(field(showing: "codex-value"), "no Codex field")
    XCTAssertTrue(fieldBeingTypedIn === codex, "typing is not in the Codex field: \(String(describing: window.firstResponder))")
    XCTAssertEqual(settings.focused, .codex, "the form's focus state did not follow")
  }

  /// ⟲ Typing in the Claude field, picking Custom again moves typing to the Codex field: the field it is
  /// behind, not the first one in the form.
  func testAnAskTakesTypingFromAnotherField() throws {
    settings.isCustom = true
    settle()
    let claude = try XCTUnwrap(field(showing: "claude-value"))
    XCTAssertTrue(window.makeFirstResponder(claude))
    settle()
    XCTAssertEqual(settings.focused, .claude, "precondition: typing in the Claude field")

    settings.codexFocus.ask()
    settle()

    XCTAssertTrue(fieldBeingTypedIn === field(showing: "codex-value"))
    XCTAssertEqual(settings.focused, .codex)
  }

  /// ⟲ An ask is done once: the field built again later (Custom left and picked by another way, a tab
  /// shown again) leaves typing where it is.
  func testADoneAskTakesNoFocusWhenTheFieldIsBuiltAgain() throws {
    pickCustom()
    let claude = try XCTUnwrap(field(showing: "claude-value"))
    XCTAssertTrue(window.makeFirstResponder(claude))
    settings.isCustom = false
    settle()

    settings.isCustom = true
    settle()

    XCTAssertTrue(fieldBeingTypedIn === claude)
  }

  /// ⟲ A target behind no text field takes no focus — not another field's — and its ask is dropped
  /// after its tries, so it can't take focus later by surprise. No field has focus first, so a move to
  /// any field shows (review-nits1002 LOW-1).
  func testAnAskBehindNoFieldTakesNothingAndIsDropped() throws {
    XCTAssertNotNil(field(showing: "claude-value"), "precondition: a field another ask could take")
    XCTAssertTrue(window.makeFirstResponder(nil))
    settle()
    XCTAssertTrue(window.firstResponder === window, "precondition: nothing has focus")

    settings.labelFocus.ask()
    let tries = TimeInterval(FocusRequestTarget.Anchor.maximumTries) * FocusRequestTarget.Anchor.retryInterval
    let deadline = Date().addingTimeInterval(tries * 6)
    while settings.labelFocus.isAsked, Date() < deadline {
      wait(seconds: 0.05)
    }
    settle()

    XCTAssertFalse(settings.labelFocus.isAsked, "the ask still waits")
    XCTAssertTrue(window.firstResponder === window, "focus moved to \(String(describing: window.firstResponder))")
    XCTAssertNil(settings.focused)
  }

  // MARK: The hold (QA pass 9 BUG-6)

  /// ⟲ Focus lost right after the ask — the window itself left holding it, as a closing menu can leave
  /// it — goes back to the field, and the form's focus state follows again.
  func testFocusLostRightAfterAnAskGoesBackToTheField() throws {
    settings.codexFocus.holdSeconds = 5
    pickCustom()
    let codex = try XCTUnwrap(field(showing: "codex-value"), "no Codex field")
    XCTAssertTrue(fieldBeingTypedIn === codex, "precondition: typing in the Codex field")

    XCTAssertTrue(window.makeFirstResponder(nil))
    XCTAssertTrue(window.firstResponder === window, "precondition: focus lost")
    settle()

    XCTAssertTrue(fieldBeingTypedIn === codex, "focus stayed lost: \(String(describing: window.firstResponder))")
    XCTAssertEqual(settings.focused, .codex)
  }

  /// ⟲ review LOW-5: taking typing back keeps what is typed and puts the caret after it. Taking focus
  /// selects all of a field's text, so the next key would replace the name being typed.
  func testTypingTakenBackPutsTheCaretAfterWhatIsTyped() throws {
    settings.codexFocus.holdSeconds = 5
    pickCustom()
    let editor = try XCTUnwrap(window.firstResponder as? NSTextView, "precondition: typing in a field")
    editor.insertText("my-model", replacementRange: editor.selectedRange())
    settle()

    XCTAssertTrue(window.makeFirstResponder(nil))
    settle()

    let back = try XCTUnwrap(window.firstResponder as? NSTextView, "focus stayed lost")
    XCTAssertTrue(KeyboardFocusReturn.field(editedBy: back) === field(showing: "my-model"), "typing is not back in the field")
    XCTAssertEqual(back.string, "my-model")
    XCTAssertEqual(back.selectedRange(), NSRange(location: 8, length: 0), "what is typed is selected: the next key replaces it")
  }

  /// ⟲ round-2 review MED-1: focus lost before anything is typed — as the menu closes — comes back as the
  /// first take left it: the saved name all selected, so typing replaces it. A caret after it would make
  /// "codex-valuemy-model", a name that is not valid.
  func testTypingTakenBackBeforeAnythingIsTypedSelectsTheSavedName() throws {
    settings.codexFocus.holdSeconds = 5
    pickCustom()
    XCTAssertNotNil(fieldBeingTypedIn, "precondition: the ask put typing in the field")

    XCTAssertTrue(window.makeFirstResponder(nil))
    settle()

    let back = try XCTUnwrap(window.firstResponder as? NSTextView, "focus stayed lost")
    XCTAssertEqual(back.string, "codex-value")
    XCTAssertEqual(back.selectedRange(), NSRange(location: 0, length: 11), "the saved name is not selected")
    back.insertText("my-model", replacementRange: back.selectedRange())
    XCTAssertEqual(back.string, "my-model", "typing did not replace the saved name")
  }

  /// ⟲ round-2 review MED-1: the row built again before anything is typed — the hold's other path — also
  /// gives the new field the saved name all selected.
  func testARowBuiltAgainBeforeAnythingIsTypedSelectsTheSavedName() throws {
    settings.codexFocus.holdSeconds = 5
    pickCustom()

    settings.codexBuild += 1
    settle()

    let back = try XCTUnwrap(window.firstResponder as? NSTextView, "focus stayed lost")
    XCTAssertTrue(KeyboardFocusReturn.field(editedBy: back) === field(showing: "codex-value"), "typing is not in the new field")
    XCTAssertEqual(back.selectedRange(), NSRange(location: 0, length: 11), "the saved name is not selected")
    back.insertText("my-model", replacementRange: back.selectedRange())
    XCTAssertEqual(back.string, "my-model", "typing did not replace the saved name")
  }

  /// ⟲ The field built again while the hold lasts — a form building its row again — gets typing: the
  /// new field's target takes the hold over.
  func testAFieldBuiltAgainDuringTheHoldGetsTyping() throws {
    settings.codexFocus.holdSeconds = 5
    pickCustom()
    let first = try XCTUnwrap(field(showing: "codex-value"))

    settings.codexBuild += 1
    settle()

    let again = try XCTUnwrap(field(showing: "codex-value"))
    XCTAssertFalse(again === first, "precondition: the field was built again")
    XCTAssertTrue(fieldBeingTypedIn === again, "typing is not in the new field: \(String(describing: window.firstResponder))")
  }

  /// ⟲ Focus the user moves to another field is theirs: the hold ends there, and focus lost later stays
  /// lost.
  func testFocusTheUserMovesElsewhereIsTheirs() throws {
    settings.codexFocus.holdSeconds = 5
    pickCustom()
    let claude = try XCTUnwrap(field(showing: "claude-value"))

    XCTAssertTrue(window.makeFirstResponder(claude))
    settle()
    XCTAssertTrue(fieldBeingTypedIn === claude, "the hold took typing back from the user's field")

    XCTAssertTrue(window.makeFirstResponder(nil))
    settle()
    XCTAssertTrue(window.firstResponder === window, "the hold outlived the user's move")
  }

  /// ⟲ The hold ends: focus lost after it stays lost.
  func testTheHoldEnds() throws {
    settings.codexFocus.holdSeconds = 0.1
    pickCustom()
    XCTAssertNotNil(fieldBeingTypedIn, "precondition: the ask put typing in the field")
    wait(seconds: 0.3)

    XCTAssertTrue(window.makeFirstResponder(nil))
    settle()

    XCTAssertTrue(window.firstResponder === window, "focus moved after the hold: \(String(describing: window.firstResponder))")
  }

  /// ⟲ An ask waits for a field SwiftUI places a little later — after a menu has closed, say — rather
  /// than being dropped after a few quick turns.
  func testAnAskWaitsForAFieldPlacedALittleLater() throws {
    XCTAssertTrue(window.makeFirstResponder(nil))
    settings.lateFocus.ask()
    wait(seconds: 0.15)
    XCTAssertTrue(settings.lateFocus.isAsked, "the ask was dropped before its field showed")

    settings.showsLateField = true
    settle()

    let late = try XCTUnwrap(field(showing: "late-value"))
    XCTAssertTrue(fieldBeingTypedIn === late, "typing is not in the field: \(String(describing: window.firstResponder))")
  }
}
