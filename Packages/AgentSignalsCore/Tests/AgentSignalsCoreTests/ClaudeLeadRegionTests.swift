import Foundation
import XCTest
@testable import AgentSignalsCore

/// cl5b, the region rule's screen half — what one look at a Claude 2.1.302 pane says, read from lane-v1o's screens
/// (`V1oScreenFixture`): the lead rows (the top through the input box's bottom rule), found structurally (review-cl5d
/// S1), and whether the look proves the conversation's flow sits at its bottom (review-cl5d M2).
final class ClaudeLeadRegionTests: XCTestCase {
  private func screen(_ name: String, file: StaticString = #filePath, line: UInt = #line) throws -> PaneScreen {
    try V1oScreenFixture.screen(name, file: file, line: line).inView()
  }

  private func leadRows(_ screen: PaneScreen, file: StaticString = #filePath, line: UInt = #line) -> [String]? {
    guard case .lead(let rows, _) = ClaudeLeadRegion.read(screen) else { return nil }
    return rows
  }

  private func provesBottom(_ screen: PaneScreen) -> Bool {
    guard case .lead(_, let proves) = ClaudeLeadRegion.read(screen) else { return false }
    return proves
  }

  // MARK: The lead rows

  /// ⟲ The lead rows run from the top through the input box's bottom rule, at 120x40, 80x24 and 58x24, idle and
  /// mid-turn: the status line, the mode line and the agent list under the rule are never lead rows (V1o F1).
  func testTheLeadRowsEndAtTheBoxsBottomRuleAtEveryWidth() throws {
    let expected = ["A120 a05": 35, "A120 b02": 35, "A80 a05": 19, "A80 c01": 19, "G58 g00-main": 19, "K58 k02": 18]
    for (name, count) in expected {
      let shown = try screen(name)
      let rows = try XCTUnwrap(leadRows(shown), name)
      XCTAssertEqual(rows.count, count, name)
      XCTAssertEqual(rows, Array(shown.rows[..<count]), name)
      XCTAssertTrue(ScreenEcho.isBottomRule(try XCTUnwrap(rows.last)), name)
    }
  }

  /// ⟲ Claude 2.1.303 (lane-v1p, a lone lead): the same box, two rows under it.
  func testTheLeadRowsOn2_1_303() throws {
    for name in ["Z6-120-r1 start", "Z6-80-r1 start", "Z7-120-r1 z7-scrolled-cr"] {
      let shown = try V1pScreenFixture.screen(name).inView()
      let rows = try XCTUnwrap(leadRows(shown), name)
      XCTAssertEqual(rows.count, shown.rows.count - 2, name)
    }
  }

  /// ⟲ V1o F1/P2: the teammates' ticker draws under the bottom rule only. A tick, the `idle` flip, a `· 1 queued` and a
  /// new agent row leave the lead rows as they were; the lead's spinner and the notice row above the box do not.
  func testTheFooterNeverChangesTheLeadRowsAndTheSpinnerDoes() throws {
    let idle = try screen("A120 a12")
    let base = try XCTUnwrap(leadRows(idle))
    for footer in [
      [39: "  ◯ v1o-mate  v1o mate                                                                            16s · ↓ 67.6k tokens"],
      [39: "  ◯ v1o-mate  v1o mate                                                                                            idle"],
      [39: "  ◯ v1o-mate  v1o mate                                                                  8s · ↓ 67.6k tokens · 1 queued"],
      [36: "  ⏵⏵ accept edits on (shift+tab to cycle) · ← for agents"],
    ] {
      XCTAssertEqual(leadRows(idle.replacing(footer).inView()), base, "\(footer)")
    }
    let turn = try screen("A120 b02")
    let spun = turn.replacing([30: "✳ Slithering… (2s · ↓ 90 tokens)"]).inView()
    XCTAssertNotEqual(leadRows(spun), leadRows(turn), "a spinner frame changes the lead rows")
    XCTAssertNotEqual(leadRows(try screen("A120 a05")), base, "the notice row is a lead row (fail closed)")
  }

  // MARK: Structural checks (review-cl5d S1)

  /// ⟲ No input box CommandOS can vouch for, no lead rows: a dialog in place of the box (no bottom rule under the
  /// cursor), the focused agent list (the cursor on its row), a permission dialog drawn in the main view.
  func testNoBoxGivesNoLeadRows() throws {
    for name in ["B120 after-f1-left", "B80 after-f1-left", "C120 k01-down", "C120 k03-enter", "D80 k03-enter", "H120 h00"] {
      XCTAssertEqual(ClaudeLeadRegion.read(try screen(name)), .unusable, name)
    }
  }

  /// ⟲ The box is the input box only when the cursor sits on one of its rows: a cursor anywhere else — in a dialog
  /// whose own two rules sit above the box, say — reads no lead rows.
  func testTheCursorMustSitInTheBox() throws {
    let idle = try screen("A120 a12")
    XCTAssertNotNil(leadRows(idle))
    XCTAssertEqual(ClaudeLeadRegion.read(idle.replacing([:], cursorRow: 12).inView()), .unusable, "the cursor in the flow")
    XCTAssertEqual(ClaudeLeadRegion.read(idle.replacing([:], cursorRow: 32).inView()), .unusable, "on the top rule")
    XCTAssertEqual(ClaudeLeadRegion.read(idle.replacing([:], cursorRow: 37).inView()), .unusable, "under the box")
    let rule = String(repeating: "─", count: 120)
    let dialog = idle.replacing([20: rule, 21: "❯ 1. Yes", 22: rule], cursorRow: 21).inView()
    XCTAssertEqual(ClaudeLeadRegion.read(dialog), .unusable, "a dialog's two rules above the box")
  }

  /// ⟲ The bottom rule is the lowest row of `─` alone, and the row after its top rule starts with a prompt mark.
  func testTheBoxNeedsTheLowestRuleAndAPromptMark() throws {
    let idle = try screen("A120 a12")
    let rule = String(repeating: "─", count: 120)
    XCTAssertEqual(ClaudeLeadRegion.read(idle.replacing([37: rule]).inView()), .unusable, "a lower rule under the box")
    XCTAssertEqual(ClaudeLeadRegion.read(idle.replacing([33: "x"]).inView()), .unusable, "a letter where the mark goes")
  }

  /// ⟲ At most `maxRowsUnderBox` rows under the box (V1o: 5 at 120x40, 6 with three agents at 58x24): a box found
  /// higher than that is not the one Claude draws at its prompt.
  func testTooManyRowsUnderTheBoxGiveNoLeadRows() throws {
    let idle = try V1oScreenFixture.screen("A120 a12")
    XCTAssertEqual(ClaudeLeadRegion.maxRowsUnderBox, 12)
    let footer = Array(repeating: "  ◯ mate  lane          1s · ↓ 1.0k tokens", count: ClaudeLeadRegion.maxRowsUnderBox - 4)
    let fits = PaneScreen(
      rows: Array(idle.rows[..<35]) + Array(idle.rows[35...38]) + footer, cursorRow: idle.cursorRow,
      cursorColumn: idle.cursorColumn, isCursorVisible: false, isAlternateScreen: true)
    XCTAssertNotNil(leadRows(fits.inView()))
    let tall = PaneScreen(
      rows: fits.rows + ["  ◯ one more  lane"], cursorRow: idle.cursorRow, cursorColumn: idle.cursorColumn,
      isCursorVisible: false, isAlternateScreen: true)
    XCTAssertEqual(ClaudeLeadRegion.read(tall.inView()), .unusable)
  }

  /// ⟲ The view must be the PTY's size: a stuck resize lets Claude draw 120-column rules into a narrower view, whose
  /// wrapped tails read as rules (review-cl5d S1). No view facts: nothing to check, no lead rows.
  func testThePTYMustBeTheViewsSize() throws {
    let idle = try V1oScreenFixture.screen("A120 a12")
    XCTAssertNotNil(leadRows(idle.inView()))
    XCTAssertEqual(ClaudeLeadRegion.read(idle.inView(ptyColumns: 80)), .unusable)
    XCTAssertEqual(ClaudeLeadRegion.read(idle.inView(ptyRows: 24)), .unusable)
    XCTAssertEqual(ClaudeLeadRegion.read(idle.inView(ptyColumns: .some(nil))), .unusable, "the PTY size unread")
    XCTAssertEqual(ClaudeLeadRegion.read(idle), .unusable, "no view facts")
    let viewed = idle.inView()
    let oneMore = PaneScreen(
      rows: viewed.rows + [""], cursorRow: viewed.cursorRow, cursorColumn: viewed.cursorColumn, isCursorVisible: false,
      isAlternateScreen: true, view: viewed.view)
    XCTAssertEqual(ClaudeLeadRegion.read(oneMore), .unusable, "rows other than the view's own count (review-cl5b L1)")
  }

  /// ⟲ Off the full-screen view the rows may be scrollback: no lead rows. A half-drawn frame is no reading at all
  /// (review-cl5d S3).
  func testOffTheFullScreenViewNoneAndMidFrameNoReading() throws {
    let idle = try screen("A120 a12")
    XCTAssertEqual(ClaudeLeadRegion.read(idle.with(alternateScreen: false).inView()), .unusable)
    XCTAssertEqual(ClaudeLeadRegion.read(idle.inView(redrawing: true)), .redrawing)
    XCTAssertEqual(
      ClaudeLeadRegion.read(idle.with(alternateScreen: false).inView(redrawing: true)), .redrawing,
      "mid-frame comes first: a frame that switches screens is half drawn too")
  }

  // MARK: The flow's bottom (review-cl5d M2)

  /// ⟲ The lead's spinner on the flow's last row — right above the notice row that sits on the box's top rule — proves
  /// the flow sits at its bottom: the spinner is the flow's last element, and scrolled it is off screen (V1o V1). A
  /// turn, a Stop hook, at every width, a short flow and a long one; and with a `⎿ Tip:` block under the spinner that
  /// ends on the flow's last row (corc's GO, from lane-v1p: the marker shows on every scrolled frame, a net 1-row
  /// scroll included) — one row, or wrapped to three at 58 columns.
  func testTheSpinnerOnTheFlowsLastRowProvesTheBottom() throws {
    for name in [
      "A120 b02", "A120 c01", "A80 b02", "A80 c01", "K58 k02", "J1 j24", "I120 i00-unscrolled", "H120 h13-enter", "K58 k18",
    ] {
      XCTAssertTrue(provesBottom(try screen(name)), name)
    }
    for name in ["Z7-120-r1 z7-scrolled-cr", "Z7-80-r1 z7-scrolled-cr"] {
      XCTAssertTrue(provesBottom(try V1pScreenFixture.screen(name).inView()), "2.1.303 \(name)")
    }
  }

  /// ⟲ Nothing else proves it: an idle lead (no spinner), a teammate's view (its spinner is the teammate's flow), a
  /// scrolled flow — 2.1.302's and 2.1.303's, one row up included (lane-v1p Z6) — and a spinner anywhere but the
  /// flow's last row or right above its tip.
  func testNothingElseProvesTheBottom() throws {
    for name in [
      "A120 a05", "A120 a12", "A80 a05", "G58 g00-main", "G120 g01-click-mate", "G80 g01-click-mate", "C120 k04-yy",
      "I120 i01-wheel-up", "I120 i1-12", "I120 i4-14", "I80 i1-12", "J2 j24",
    ] {
      XCTAssertFalse(provesBottom(try screen(name)), name)
    }
    for name in [
      "Z6-120-r1 start", "Z6-120-r1 z6-up1", "Z6-120-r1 z6-up1-down1", "Z6-80-r1 z6-up1", "Z5b-120-r1 z5-up1",
      "Z7-120-r1 z7-focus-in", "Z7-80-r1 z7-focus-in", "Z3-120-r1 z3-type-scrolled",
    ] {
      XCTAssertFalse(provesBottom(try V1pScreenFixture.screen(name).inView()), "2.1.303 \(name)")
    }
    let mate = try screen("G120 g01-click-mate")
    XCTAssertFalse(provesBottom(mate.replacing([29: "", 30: mate.rows[29]]).inView()), "a teammate's spinner on its flow's last row")
    let turn = try screen("A120 b02")
    XCTAssertFalse(provesBottom(turn.replacing([29: turn.rows[30], 30: ""]).inView()), "one row higher")
    XCTAssertFalse(
      provesBottom(turn.replacing([30: "✢ Slithering… (1s · ↓ 83 tokens) Jump to bottom (click) ↓"]).inView()),
      "a scrolled marker on the spinner's row")
    XCTAssertFalse(
      provesBottom(turn.replacing([12: "                     1 new message (click) ↓"]).inView()),
      "a scrolled marker anywhere")
    let tipped = try screen("H120 h13-enter")
    XCTAssertFalse(provesBottom(tipped.replacing([29: "⏺ lead-ok"]).inView()), "a tip under no spinner")
    XCTAssertFalse(
      provesBottom(tipped.replacing([30: "     and verify its suggested edits"]).inView()), "tip rows with no tip's first row")
  }

  /// V1o K58 k18 (a three-row tip under the spinner, 58x24) scrolled up one row: every flow row one down, `marker` centered
  /// on the flow's last row (top rule − 2), as Claude draws its scrolled marker (review-cl5b probe 3).
  private func scrolledOneRow(_ marker: String) throws -> PaneScreen {
    let base = try V1oScreenFixture.screen("K58 k18")
    var rows = base.rows
    for row in stride(from: 14, through: 1, by: -1) { rows[row] = base.rows[row - 1] }
    rows[0] = ""
    rows[14] = String(repeating: " ", count: (58 - marker.count) / 2) + marker
    return PaneScreen(
      rows: rows, cursorRow: base.cursorRow, cursorColumn: base.cursorColumn, isCursorVisible: false, isAlternateScreen: true
    ).inView()
  }

  /// ⟲ review-cl5b SHOULD-1: Claude 2.1.303 draws its scrolled marker in more forms than `… (click) ↓`: with no mouse
  /// event seen yet or mouse clicks off (`Jump to bottom: fn+↓ to scroll`), with `scroll:bottom` rebound
  /// (`Jump to bottom (<binding>) ↓`), off macOS (`Jump to bottom ↓`), or as bare words in a narrow pane — each with its
  /// `N new message(s)` twin. A flow scrolled one row proves nothing under any of them, and each says the flow is off its
  /// bottom.
  func testEveryMarkerFormShowsTheFlowOffItsBottom() throws {
    XCTAssertTrue(provesBottom(try screen("K58 k18")), "the unscrolled frame proves")
    for marker in [
      "Jump to bottom (click) ↓", "Jump to bottom: fn+↓ to scroll", "Jump to bottom (ctrl+shift+b) ↓", "Jump to bottom ↓",
      "Jump to bottom", "1 new message ↓", "2 new messages (click) ↓", "3 new messages: fn+↓ to scroll", "1 new message",
    ] {
      let shown = try scrolledOneRow(marker)
      XCTAssertFalse(provesBottom(shown), marker)
      XCTAssertTrue(ClaudeLeadRegion.showsOffBottom(shown), marker)
    }
    XCTAssertFalse(ClaudeLeadRegion.showsOffBottom(try screen("K58 k18")))
    XCTAssertTrue(ClaudeLeadRegion.showsOffBottom(try screen("C120 k04-yy")), "a teammate's view")
    XCTAssertTrue(ClaudeLeadRegion.showsOffBottom(try screen("C120 k01-down")), "a view CommandOS can't place")
  }

  /// ⟲ review-cl5b SHOULD-1: a tip's wrapped row is exactly five blanks, then text — a centered row under the tip,
  /// whatever its words, is none, so the flow scrolled one row proves nothing even with no marker word in it.
  func testATipsWrappedRowIsExactlyFiveBlanksThenText() throws {
    XCTAssertTrue(ClaudeLeadRegion.isTipContinuation("     and verify its suggested edits"))
    for row in ["      six blanks", "    four blanks", "     ", String(repeating: " ", count: 20) + "centered"] {
      XCTAssertFalse(ClaudeLeadRegion.isTipContinuation(row), "[\(row)]")
    }
    XCTAssertFalse(provesBottom(try scrolledOneRow("a centered line")))
  }

  /// ⟲ review-cl5b L2: a tip under the spinner wraps to `maxTipContinuationRows` (4) rows at most; one that seems to
  /// wrap to more is not read as a tip.
  func testATipWrapsToFourRowsAtMost() throws {
    let tipped = try screen("H120 h13-enter")
    let spinner = tipped.rows[29]
    let tipStart = tipped.rows[30]
    let wrapped = "     more of the tip"
    let four = tipped.replacing([25: spinner, 26: tipStart, 27: wrapped, 28: wrapped, 29: wrapped, 30: wrapped]).inView()
    XCTAssertTrue(provesBottom(four))
    let five = tipped.replacing([24: spinner, 25: tipStart, 26: wrapped, 27: wrapped, 28: wrapped, 29: wrapped, 30: wrapped]).inView()
    XCTAssertFalse(provesBottom(five))
    XCTAssertEqual(ClaudeLeadRegion.maxTipContinuationRows, 4)
  }

  /// ⟲ The spinner's shape: a spinner glyph, a blank, one word, `…`, then nothing (2.1.303 at a turn's start:
  /// `✻ Enchanting…`, lane-v1p) or ` (…)`. A finished turn's line (`✻ Worked for 1m 3s`), a tool row and the bullet
  /// are not it.
  func testTheSpinnerShape() {
    for row in [
      "✢ Slithering… (1s · ↓ 83 tokens)", "· Baking… (1s · ↓ 1.3k tokens)", "✽ Slithering… (running Stop hook · 6s · ↓ 121 tokens)",
      "✶ Whirlpooling… (running Stop hook · 16s · ↓ 1.3k tokens)", "✳ Recombobulating… (0s · ↓ 2 tokens)", "✻ Nesting… (16s · ↓ 1.3k tokens)",
      "✻ Enchanting…", "✻ Tinkering…",
    ] {
      XCTAssertTrue(ClaudeLeadRegion.isSpinner(row), row)
    }
    for row in [
      "✻ Worked for 1m 3s", "✻ Sautéed for 0s · done", "⏺ Running 1 shell command · 4s…", "  Running 1 shell command…",
      "⏺ lead-ok", "✢ Slithering… (1s", "✢  Slithering… (1s)", "x Slithering… (1s)", "✢ Two words… (1s)", "✢ Slithering… x", "",
    ] {
      XCTAssertFalse(ClaudeLeadRegion.isSpinner(row), row)
    }
  }
}

extension PaneScreen {
  /// The same screen as the App's view gives it: with view facts whose size is the screen's (its columns are its
  /// widest row, the rules' width) and the PTY's as given, the same by default. `redrawing`: mid-frame.
  func inView(ptyColumns: Int?? = .none, ptyRows: Int?? = .none, redrawing: Bool = false) -> PaneScreen {
    let columns = rows.map(\.count).max() ?? 0
    let feed = ViewFeed.Snapshot(framesHanded: 1, framesFed: 1, fedBytes: 1, secondsSinceFed: 0, secondsOldestInFlight: nil)
    let view = ViewFacts(
      columns: columns, rows: rows.count, ptyColumns: ptyColumns ?? columns, ptyRows: ptyRows ?? rows.count,
      topVisibleRow: 0, bufferBase: 0, feed: feed,
      focus: .init(isFirstResponder: true, isWindowKey: true, isAppActive: true, isFocusReporting: true))
    return PaneScreen(
      rows: rows, cursorRow: cursorRow, cursorColumn: cursorColumn, isCursorVisible: isCursorVisible,
      isAlternateScreen: isAlternateScreen, isRedrawing: redrawing, view: view)
  }
}
