import Foundation
import XCTest
@testable import AgentSignalsCore

/// V1r, review-graph SHOULD-1: Claude's input box reads `empty` only on positive evidence — one row, exactly as Claude
/// draws an empty box (its mark and no-break space), the caret right after them. Live on Claude 2.1.303 (lane-graph's
/// `ClaudeLiveGraphemeRowsTests`): a skin tone typed alone merges into the no-break space in column 1, a cluster the
/// flattened text drops whole, and no-break spaces or U+1680 typed flatten away. Each read as an empty box, and a
/// message stood on that look with the draft still in the box.
final class ClaudeEmptyBoxTests: XCTestCase {
  private func idle() throws -> PaneScreen {
    try ClaudePasteEchoFixture.screen(ClaudePasteEchoFixture.point("w56x40", nil, "before"))
  }

  /// Claude's idle box (2.1.296, `w56x40` before its write) with its row replaced, the caret at `column`.
  private func box(_ row: String, caretAt column: Int) throws -> PaneScreen {
    let idle = try idle()
    return idle.withRows([idle.cursorRow: row], cursorColumn: column)
  }

  /// ⟲ The empty box as Claude draws it — the mark and its no-break space, or the mark alone — the caret after them.
  func testAnEmptyBoxReadsEmpty() throws {
    let idle = try idle()
    XCTAssertEqual(idle.rows[idle.cursorRow], "❯\u{A0}", "the captured idle box")
    XCTAssertEqual(ScreenEcho.before(on: idle), .empty)
    XCTAssertEqual(ScreenEcho.before(on: try box("❯", caretAt: 2)), .empty, "the mark alone")
    XCTAssertEqual(ScreenEcho.before(on: try box("❯\u{A0}", caretAt: 3)), .notEmpty, "the caret past the mark's blank")
  }

  /// ⟲ Drafts the flattened text dropped: a combining scalar typed alone merges into the mark's no-break space (the
  /// caret clicked before it stands right after the mark), and typed no-break spaces or U+1680 are whitespace (the
  /// caret at their end stands at the row's end). Each read as an empty box before.
  func testABlankOrMergedDraftIsNotEmpty() throws {
    let drafts: [(name: String, row: String, column: Int)] = [
      ("a skin tone merged into the mark's blank", "❯\u{A0}\u{1F3FD}", 2),
      ("two skin tones merged", "❯\u{A0}\u{1F3FB}\u{1F3FF}", 2),
      ("a lone keycap mark merged", "❯\u{A0}\u{20E3}", 2),
      ("no-break spaces typed, the caret at their end", "❯\u{A0}\u{A0}\u{A0}", 4),
      ("U+1680 typed, the caret at its end", "❯\u{A0}\u{1680}", 3),
    ]
    for draft in drafts {
      let screen = try box(draft.row, caretAt: draft.column)
      XCTAssertEqual(ScreenEcho.before(on: screen), .notEmpty, draft.name)
      XCTAssertEqual(ClaudeBoxLook(on: screen, at: Clock.at(9)).box, .notEmpty, "\(draft.name): the box look")
    }
    let idle = try idle()
    let row = idle.cursorRow
    let secondRow = idle.withRows([row + 1: "  more", row + 2: idle.rows[row - 1]], cursorRow: row, cursorColumn: 2)
    XCTAssertEqual(ScreenEcho.before(on: secondRow), .notEmpty, "an empty first row, the caret on it, text under it")
  }

  /// ⟲ The owner typed a skin tone (a text edit) and clicked before it: the look at that box never answers the draft
  /// hold, so a message and the handoff request wait for the owner. The idle box still answers it.
  func testAMergedDraftKeepsTheDraftHold() throws {
    let typed = AgentInputStateMachine.claudeAtPrompt()
      .recordingUserInput(at: Clock.at(20), isSubmitKey: false, isTextEdit: true)
    let merged = ClaudeBoxLook(on: try box("❯\u{A0}\u{1F3FD}", caretAt: 2), at: Clock.at(29))
    let empty = ClaudeBoxLook(on: try idle(), at: Clock.at(29))
    XCTAssertEqual(typed.unsentInput(now: Clock.at(30), seen: merged), .draft)
    XCTAssertNil(typed.unsentInput(now: Clock.at(30), seen: empty), "an erased draft's empty box answers it")
    for kind in [WriteKind.message, .handoffRequest] {
      let held = typed.injectionVerdict(for: kind, now: Clock.at(30), context: openContext(claudeBox: merged))
      XCTAssertEqual(held.holds, [.userTyping], "\(kind)")
      let open = typed.injectionVerdict(for: kind, now: Clock.at(30), context: openContext(claudeBox: empty))
      XCTAssertEqual(open.holds, [], "\(kind): the empty box")
    }
  }
}
