import Foundation
import XCTest
@testable import AgentSignalsCore

/// CX3 (#58): the overlays as Codex 0.164.0 draws them. `cx3-0164-overlay-screens.txt` is lane-cx3's zero-spend capture (the real TUI
/// against a local stand-in and a tiny MCP probe); `cx1-0164-screens.txt` is CX1's. The lists are exact: a new capture needs a row here.
final class CodexApprovalShapesTests: XCTestCase {
  static let cx3Path = "codex/cx3-0164-overlay-screens.txt"
  private static let cx1Path = "codex/cx1-0164-screens.txt"

  /// Every overlay screen of CX3's capture, by its kind. Every other screen of it reads as no overlay.
  private static let cx3Overlays: [String: CodexApprovalKind] = {
    var kinds: [String: CodexApprovalKind] = [:]
    for name in [
      "x-exec-120", "x-exec-after-noop-x", "x-exec-moved-2", "x-exec-moved-3", "x-exec-moved-wrapped", "x-exec-80", "x-exec-60",
      "x-exec-40", "x-execlong-120", "x-execlong-80", "x-execlong-60", "x-execlong-40", "g-under-exec", "u-sub-exec", "u-sub-exec-80",
      "u-sub-exec-60", "u-sub-exec-40", "m-exec-silent", "m-exec-after-tab", "m-exec-after-paste",
    ] { kinds[name] = .exec }
    for name in ["x-patch-120", "x-patch-80", "x-patch-60", "x-patch-40", "u-sub-patch"] { kinds[name] = .patch }
    for name in [
      "x-mcp-120", "x-mcp-moved-2", "x-mcp-80", "x-mcp-60", "x-mcp-40", "m-mcpargs-120", "m-mcpargs-80", "m-mcpargs-60",
      "m-mcp-after-tab", "m-mcp-after-paste", "m-sub-mcp", "m-sub-mcp-80", "m-sub-mcp-60",
    ] { kinds[name] = .mcpTool }
    for name in [
      "f-text-120", "f-text-typed", "f-text-long", "f-text-long-80", "f-text-long-60", "f-text-long-40", "f-two-first",
      "f-two-first-typed", "f-two-second", "f-two-second-typed", "f-enum-120", "f-enum-moved", "f-bool-120", "f-opt-120",
      "f-opt-after-enter", "g-opt-form", "g-opt-after-enter1", "g-opt-after-enter2", "g-req-form", "g-req-empty-enter", "g-req-typed",
      "g-two-120", "g-two-80", "g-two-60", "g-two-40", "g-under-form", "n-mix-select", "n-mix-select-80", "n-mix-select-60",
      "n-mix-select-40", "n-mix-text", "n-mix-text-typed", "n-mix-back-to-select", "n-form-after-tab", "n-form-after-paste",
    ] { kinds[name] = .form }
    return kinds
  }()

  /// CX1's overlay screens: the turn session's exec overlay, and each kind's first capture.
  private static let cx1Overlays: [String: CodexApprovalKind] = [
    "a-T3-exec-approval": .exec, "o-O1-exec-overlay": .exec, "o-O2-patch-overlay": .patch, "o-O3-mcptool-overlay": .mcpTool,
    "f-O4-elicit-form": .form, "f-O4-elicit-typed": .form,
  ]

  private func screen(_ name: String, in path: String = cx3Path) throws -> PaneScreen {
    try CodexScreenFixture.screen(name, in: path)
  }

  private func reading(_ screen: PaneScreen) -> CodexScreenReading {
    CodexScreenReader.read(screen, hasHadSubAgent: false, threadName: nil)
  }

  /// The same screen with its rows changed by `change`.
  private func changed(
    _ screen: PaneScreen, cursorVisible: Bool? = nil, cursorRow: Int? = nil, _ change: (inout [String]) -> Void = { _ in }
  ) -> PaneScreen {
    var rows = screen.rows
    change(&rows)
    return PaneScreen(
      rows: rows, cursorRow: cursorRow ?? screen.cursorRow, cursorColumn: screen.cursorColumn,
      isCursorVisible: cursorVisible ?? screen.isCursorVisible, isAlternateScreen: screen.isAlternateScreen)
  }

  private func index(of text: String, in screen: PaneScreen) throws -> Int {
    try XCTUnwrap(screen.rows.lastIndex { $0.contains(text) }, "no row with \(text)")
  }

  // MARK: "Hooks need review"

  /// The screen from CX4's recorded rows. No capture holds it yet: the rows are the evidence's, at `selected`.
  private func hooksScreen(selected: Int = 0, title: String = "Hooks need review", footer: String = "enter confirm · esc skip") -> PaneScreen {
    let options = CodexApprovalShapes.hooksOptions.enumerated().map { "\($0.offset == selected ? "› " : "  ")\($0.element)" }
    let rows = ["", "  \(title)", "  1 hook is new or changed.", "  Hooks can run outside the sandbox after you trust them.", ""] + options + ["", "  \(footer)", ""]
    return PaneScreen(rows: rows, cursorRow: 5, cursorColumn: 0, isCursorVisible: false, isAlternateScreen: true, isRedrawing: false)
  }

  /// ⟲ It reads as its own dialog, with any option selected, and holds with words that name it: a typed Enter would pick Review hooks. It is a
  /// dialog, not a permission prompt. A list with other words is none of it.
  func testHooksNeedReviewIsItsOwnDialog() {
    for selected in 0..<3 {
      let screen = hooksScreen(selected: selected)
      XCTAssertEqual(CodexApprovalShapes.kind(on: screen), .hooksReview)
      XCTAssertEqual(CodexScreenReader.read(screen, hasHadSubAgent: false, threadName: nil), .approval(.hooksReview))
    }
    XCTAssertFalse(CodexApprovalKind.hooksReview.isPermission)
    XCTAssertEqual(CodexApprovalKind.hooksReview.hold, .codexHooksReview)
    XCTAssertEqual(InjectionHold.codexHooksReview.text, "Codex is asking you to review its hooks, so Corc holds its messages until you answer.")
    XCTAssertNil(CodexApprovalShapes.kind(on: hooksScreen(title: "Hooks changed")))
    XCTAssertNil(CodexApprovalShapes.kind(on: hooksScreen(footer: "enter confirm")))
  }

  /// ⟲ The real hooks screen from the C0b capture reads as the dialog, on its rows as they came.
  func testTheCapturedHooksScreenReadsAsTheDialog() throws {
    let rows = try C0bFixture.screen("Hooks need review").components(separatedBy: "\n")
    let screen = PaneScreen(rows: rows, cursorRow: 0, cursorColumn: 0, isCursorVisible: false, isAlternateScreen: true, isRedrawing: false)
    XCTAssertEqual(CodexApprovalShapes.kind(on: screen), .hooksReview)
  }

  /// ⟲ The hold, for every kind Corc types, Deliver Now too: not one byte, and no look at the box stands in for it.
  func testHooksNeedReviewHoldsEveryKind() {
    let reading = CodexScreenReader.read(hooksScreen(), hasHadSubAgent: false, threadName: nil)
    let look = ClaudeBoxLook(codexOn: hooksScreen(), hasHadSubAgent: false, threadName: nil, at: Clock.at(9))
    XCTAssertEqual(look.box, .notSeen)
    let machine = AgentInputStateMachine(subscription: .codexPersonal, generation: 1)
    let context = VerdictContext(writeGate: .allowed, terminal: TerminalModeTracker(), claudeBox: look, codexScreen: reading)
    for kind in WriteKind.allCases {
      XCTAssertTrue(machine.injectionVerdict(for: kind, now: Clock.at(9), context: context).holds.contains(.codexHooksReview), "\(kind)")
    }
  }

  // MARK: The captured shapes

  /// ⟲ Every captured overlay reads as its own kind, at every width, a selection moved, a long command, a sub-agent's request; a form
  /// with its cursor shown or hidden. The screen reader says the same.
  func testEveryCapturedOverlayReadsAsItsKind() throws {
    for (path, overlays) in [(Self.cx3Path, Self.cx3Overlays), (Self.cx1Path, Self.cx1Overlays)] {
      let screens = try CodexScreenFixture.screens(in: path)
      for (name, kind) in overlays {
        let shown = try XCTUnwrap(screens[name], "no screen \(name)")
        XCTAssertEqual(CodexApprovalShapes.kind(on: shown), kind, name)
        XCTAssertEqual(reading(shown), .approval(kind), name)
        XCTAssertEqual(CodexOverlayLook(on: shown).reading, .shows(kind), name)
      }
    }
  }

  /// ⟲ The false-positive sweep: every other screen of every Codex capture reads as no overlay — every 0.164 fixture, and the 0.161
  /// sub-agent and animation captures. A false positive would hide a draft.
  func testNoOtherCapturedScreenReadsAsAnOverlay() throws {
    let sweeps: [(String, [String: CodexApprovalKind])] = [
      (Self.cx3Path, Self.cx3Overlays), (Self.cx1Path, Self.cx1Overlays), (CodexScreenFixture.path, [:]),
      (CodexScreenFixture.effortAnimationPath, [:]),
    ]
    var swept = 0
    for (path, overlays) in sweeps {
      let screens = try CodexScreenFixture.screens(in: path)
      XCTAssertTrue(Set(overlays.keys).isSubset(of: screens.keys), path)
      for (name, shown) in screens where overlays[name] == nil {
        swept += 1
        XCTAssertNil(CodexApprovalShapes.kind(on: shown), "\(path): \(name)")
        XCTAssertNotEqual(CodexOverlayLook(on: shown).reading, .shows(.exec), "\(path): \(name)")
        if case .approval = reading(shown) { XCTFail("\(path): \(name) reads as an approval") }
      }
    }
    XCTAssertGreaterThan(swept, 100, "the sweep lost its screens")
  }

  /// ⟲ The list is exact: CX3's capture has no overlay this table doesn't name, and no name it doesn't hold.
  func testTheCapturesListIsExact() throws {
    let screens = try CodexScreenFixture.screens(in: Self.cx3Path)
    let read = screens.filter { CodexApprovalShapes.kind(on: $0.value) != nil }
    XCTAssertEqual(Set(read.keys), Set(Self.cx3Overlays.keys))
  }

  /// ⟲ An overlay's kind says what it holds, in the words a Claude pane's prompt and dialog already have.
  func testEachKindHoldsWithTheWordsClaudePanesHave() {
    XCTAssertEqual(CodexScreenReading.approval(.exec).hold, .permissionPrompt)
    XCTAssertEqual(CodexScreenReading.approval(.patch).hold, .permissionPrompt)
    XCTAssertEqual(CodexScreenReading.approval(.mcpTool).hold, .permissionPrompt)
    XCTAssertEqual(CodexScreenReading.approval(.form).hold, .elicitationDialog)
  }

  // MARK: Fail closed: anything not captured reads as none

  /// ⟲ A1: an unknown overlay is never an approval. Network access, permissions and input to a terminal share the list's footer and
  /// options; each differs in a word, and none is read. They still hold: the cursor is hidden.
  func testAnUnknownOverlayIsNeverAnApproval() throws {
    let exec = try screen("x-exec-120")
    let title = try index(of: "Would you like to run", in: exec)
    for other in [
      "  Do you want to approve network access to \"example.com\"?", "  Would you like to grant these permissions?",
      "  Would you like to send input to terminal 7?", "  Would you like to send input to the existing terminal?",
    ] {
      let unknown = changed(exec) { $0[title] = other }
      XCTAssertNil(CodexApprovalShapes.kind(on: unknown), other)
      XCTAssertEqual(reading(unknown), .cannotTell(.inputBoxHidden), other)
    }
    // The network overlay's own first option, under the run title.
    let option = try index(of: "1. Yes, proceed (y)", in: exec)
    XCTAssertNil(CodexApprovalShapes.kind(on: changed(exec) { $0[option] = "› 1. Yes, just this once (y)" }))
    // A footer in other words: a picker's.
    let footer = exec.rows.count - 1
    XCTAssertNil(CodexApprovalShapes.kind(on: changed(exec) { $0[footer] = "  Press enter to confirm or esc to go back" }))
    // Rows that aren't options, two selected, none selected, numbers that skip, no title at all.
    let second = option + 1
    XCTAssertNil(CodexApprovalShapes.kind(on: changed(exec) { $0[second] = "  something else" }))
    XCTAssertNil(CodexApprovalShapes.kind(on: changed(exec) { $0[second] = "› 2. Yes" }))
    XCTAssertNil(CodexApprovalShapes.kind(on: changed(exec) { $0[option] = "  1. Yes, proceed (y)" }))
    XCTAssertNil(CodexApprovalShapes.kind(on: changed(exec) { $0[second] = "  3. Yes" }))
    XCTAssertNil(CodexApprovalShapes.kind(on: changed(exec) { $0[title] = "  Something else altogether" }))
    // A list with the cursor shown is no list Corc has seen.
    XCTAssertNil(CodexApprovalShapes.kind(on: changed(exec, cursorVisible: true)))
  }

  /// ⟲ A field that isn't quite one reads as none: a footer in other words, a tip more, no `Field` row, a `Field` row in other
  /// words; a text field whose cursor isn't in its input rows; a select field with no selected row, or two.
  func testAnUnknownFieldIsNeverAnApproval() throws {
    let text = try screen("f-text-typed")
    let footer = try index(of: "enter to submit", in: text)
    let field = try index(of: "Field 1/1", in: text)
    XCTAssertEqual(CodexApprovalShapes.kind(on: text), .form)
    for other in ["  enter to submit | ctrl+x to do more | esc to cancel", "  enter to go on | esc to cancel", "  esc to cancel"] {
      XCTAssertNil(CodexApprovalShapes.kind(on: changed(text) { $0[footer] = other }), other)
    }
    for other in ["  Question 1/1", "  Other 1/1", "  Field 1", "  Field a/b", "  Field 1/1 (1 optional unanswered)", "  Field 1/1 extra words here"] {
      XCTAssertNil(CodexApprovalShapes.kind(on: changed(text) { $0[field] = other }), other)
    }
    // The last row isn't empty: a composer's hint row.
    let last = text.rows.count - 1
    XCTAssertNil(CodexApprovalShapes.kind(on: changed(text) { $0[last] = "  ? for shortcuts" }))
    // The cursor outside the input: on the prompt above, or on the footer.
    XCTAssertNil(CodexApprovalShapes.kind(on: changed(text, cursorRow: field + 1)))
    XCTAssertNil(CodexApprovalShapes.kind(on: changed(text, cursorRow: footer)))
    // Rows that aren't the input's, between the cursor and the prompt mark or under the cursor.
    let input = try index(of: "› red", in: text)
    XCTAssertNil(CodexApprovalShapes.kind(on: changed(text, cursorRow: input + 1) { $0[input + 1] = "  not indented as input" }))
    XCTAssertNil(CodexApprovalShapes.kind(on: changed(text) { $0[input + 1] = "  not indented as input" }))
    let enumForm = try screen("f-enum-120")
    let one = try index(of: "1. small", in: enumForm)
    XCTAssertEqual(CodexApprovalShapes.kind(on: enumForm), .form)
    XCTAssertNil(CodexApprovalShapes.kind(on: changed(enumForm) { $0[one] = "    1. small" }), "none selected")
    XCTAssertNil(CodexApprovalShapes.kind(on: changed(enumForm) { $0[one + 1] = "  › 2. large" }), "two selected")
  }

  /// ⟲ M2, the anchor: an overlay's footer counts only on the screen's last rows. The transcript can quote one whole (an agent printing a
  /// captured overlay, as these very tests do): with Codex's own input box under it, list or field, cursor shown or hidden, on the input box or
  /// inside the quote, it is no approval. With a hint row and with none.
  func testAQuotedOverlayInATranscriptIsNoApproval() throws {
    let idle = try screen("m-after-tab-turn").rows.suffix(4)
    let drafted = try screen("g-under-form-after").rows.suffix(4)
    for name in ["x-exec-120", "x-patch-120", "u-sub-exec", "x-mcp-120", "m-sub-mcp", "f-text-typed", "f-enum-120", "g-two-60", "n-mix-select"] {
      let overlay = try screen(name)
      XCTAssertNotNil(CodexApprovalShapes.kind(on: overlay), name)
      for bottom in [idle, drafted] {
        let rows = Array(overlay.rows.dropFirst(bottom.count)) + bottom
        let inputRow = rows.count - bottom.count
        for (cursorVisible, cursorRow) in [(false, inputRow), (true, inputRow), (true, overlay.cursorRow - bottom.count)] where cursorRow >= 0 {
          let quoted = PaneScreen(
            rows: rows, cursorRow: cursorRow, cursorColumn: overlay.cursorColumn, isCursorVisible: cursorVisible, isAlternateScreen: true)
          XCTAssertNil(CodexApprovalShapes.kind(on: quoted), "\(name), cursor \(cursorVisible) at \(cursorRow)")
          if case .approval = reading(quoted) { XCTFail("\(name) reads as an approval") }
        }
      }
    }
  }

  /// ⟲ A question the MCP server writes to look like a tool's approval, over options with no `Allow` first, stays a form.
  func testAFormThatLooksLikeAToolsApprovalStaysAForm() throws {
    let enumForm = try screen("f-enum-120")
    let prompt = try index(of: "pick one", in: enumForm)
    let form = changed(enumForm) { $0[prompt] = "  Allow the x MCP server to run tool \"y\"?" }
    XCTAssertEqual(CodexApprovalShapes.kind(on: form), .form)
  }

  /// ⟲ A half-drawn frame, no view, no full screen: a look says nothing, and reads no overlay from rows that may be half old.
  func testALookThatCannotTellSaysNothing() throws {
    let exec = try screen("x-exec-120")
    XCTAssertEqual(CodexOverlayLook(on: nil).reading, .cannotTell)
    let redrawing = PaneScreen(
      rows: exec.rows, cursorRow: exec.cursorRow, cursorColumn: 0, isCursorVisible: false, isAlternateScreen: true, isRedrawing: true)
    XCTAssertEqual(CodexOverlayLook(on: redrawing).reading, .cannotTell)
    XCTAssertEqual(reading(redrawing), .cannotTell(.redrawing))
    let scrollback = PaneScreen(
      rows: exec.rows, cursorRow: exec.cursorRow, cursorColumn: 0, isCursorVisible: false, isAlternateScreen: false)
    XCTAssertEqual(CodexOverlayLook(on: scrollback).reading, .cannotTell)
    XCTAssertEqual(reading(scrollback), .cannotTell(.notFullScreen))
  }

  /// ⟲ A5: an approval is never read as Codex's input box. The selected option's `› 1. …` looks like the input box's prompt row: with
  /// the shape broken so the overlay reads as none, and its cursor shown there, it still isn't the main conversation.
  func testNoOverlayReadsAsTheMainInputBox() throws {
    for (name, _) in Self.cx3Overlays {
      let overlay = try screen(name)
      XCTAssertNotEqual(reading(overlay), .mainConversation, name)
      guard let selected = overlay.rows.lastIndex(where: { $0.hasPrefix("› ") }) else { continue }
      let unread = changed(overlay, cursorVisible: true, cursorRow: selected) { $0[$0.count - 1] += " (unknown)" }
      XCTAssertNotEqual(reading(unread), .mainConversation, name)
    }
  }
}
