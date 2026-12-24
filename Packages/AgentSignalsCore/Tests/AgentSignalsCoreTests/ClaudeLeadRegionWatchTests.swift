import Foundation
import XCTest
@testable import AgentSignalsCore

/// cl5b, the region rule's fold: the looks at one Claude pane's view, in order, with the frame each look drew through
/// and that frame's time, and the owner's inputs that may scroll — to when the lead rows last changed, the last frame a
/// look drew (review-cl5d S2), and whether the flow is known to sit at its bottom (review-cl5d M2).
final class ClaudeLeadRegionWatchTests: XCTestCase {
  private let session = UUID(uuidString: "00000000-0000-4000-8000-00000000c15b")!
  private let quiet = AgentInputStateMachine.quietOutputSeconds

  private func screen(_ name: String) throws -> PaneScreen { try V1oScreenFixture.screen(name).inView() }

  /// An idle lead with a busy teammate (V1o A120 a12), its ticker at `seconds`.
  private func idle(tick seconds: Int) throws -> PaneScreen {
    let shown = try V1oScreenFixture.screen("A120 a12")
    let row = "  ◯ v1o-mate  v1o mate" + String(repeating: " ", count: 76) + "\(seconds)s · ↓ 67.6k tokens"
    return shown.replacing([39: row]).inView()
  }

  /// The lead's turn (V1o A120 b02), its spinner at `seconds`: the flow's last row, so it proves the bottom.
  private func turn(_ seconds: Int) throws -> PaneScreen {
    let shown = try V1oScreenFixture.screen("A120 b02")
    let glyphs = ["✢", "✳", "✶", "✻", "✽"]
    return shown.replacing([30: "\(glyphs[seconds % glyphs.count]) Slithering… (\(seconds)s · ↓ 83 tokens)"]).inView()
  }

  /// The watch after the lead's turn at 1–5 s (frames 1–5) and the idle lead from 6 s (frame 6): at the bottom,
  /// lead rows unchanged since 6 s.
  private func afterATurn() throws -> ClaudeLeadRegionWatch {
    var watch = ClaudeLeadRegionWatch()
    for second in 1...5 { watch = watch.looking(at: try turn(second), session: session, fedThrough: UInt64(second), at: Clock.at(Double(second))) }
    return watch.looking(at: try idle(tick: 6), session: session, fedThrough: 6, at: Clock.at(6))
  }

  /// `readThrough`: the last frame the monitor read — by default the last the view drew.
  private func isQuiet(_ watch: ClaudeLeadRegionWatch, now: Double, readThrough: UInt64?? = .none) -> Bool {
    guard let snapshot = watch.snapshot else { return false }
    return snapshot.reading(isScrollInputProven: false)
      .isQuiet(for: quiet, now: Clock.at(now), readThrough: readThrough ?? snapshot.drawnThrough)
  }

  private func isAtBottom(_ watch: ClaudeLeadRegionWatch, isScrollInputProven: Bool = false) -> Bool? {
    watch.snapshot?.isAtBottom(isScrollInputProven: isScrollInputProven)
  }

  // MARK: Lead rows

  /// ⟲ V1o P2: ticker-only looks never move the lead rows' quiet time; a spinner look does. Ticks at 7…12 s: the
  /// lead rows are quiet from 6 s, so 1 s later and every tick after.
  func testTickerLooksKeepTheQuietTimeAndSpinnerLooksMoveIt() throws {
    var watch = try afterATurn()
    XCTAssertFalse(isQuiet(watch, now: 6.9))
    for tick in 7...12 { watch = watch.looking(at: try idle(tick: tick), session: session, fedThrough: UInt64(tick), at: Clock.at(Double(tick))) }
    XCTAssertEqual(watch.snapshot?.quietSince, Clock.at(6))
    XCTAssertTrue(isQuiet(watch, now: 12.05))
    watch = watch.looking(at: try turn(13), session: session, fedThrough: 13, at: Clock.at(13))
    XCTAssertEqual(watch.snapshot?.quietSince, Clock.at(13))
    XCTAssertFalse(isQuiet(watch, now: 13.9))
    XCTAssertTrue(isQuiet(watch, now: 14.0))
  }

  /// ⟲ The first look is a change at its time: nothing before it says how long the rows stood.
  func testTheFirstLookIsAChange() throws {
    let watch = ClaudeLeadRegionWatch().looking(at: try turn(3), session: session, fedThrough: 3, at: Clock.at(3))
    XCTAssertEqual(watch.snapshot?.quietSince, Clock.at(3))
    XCTAssertNil(ClaudeLeadRegionWatch().snapshot, "no look, no snapshot")
  }

  /// ⟲ review-cl5d S3: a half-drawn look is no reading — it moves neither the quiet time nor the last frame drawn, and
  /// the next whole look compares with the last whole one. The lagging frame keeps the rule closed meanwhile.
  func testAMidFrameLookIsNoReading() throws {
    var watch = try afterATurn()
    watch = watch.looking(at: try turn(7).inView(redrawing: true), session: session, fedThrough: 7, at: Clock.at(7))
    XCTAssertEqual(watch.snapshot?.quietSince, Clock.at(6))
    XCTAssertEqual(watch.snapshot?.drawnThrough, 6)
    XCTAssertFalse(isQuiet(watch, now: 8, readThrough: 7), "frame 7 is read and not drawn whole")
    watch = watch.looking(at: try idle(tick: 8), session: session, fedThrough: 8, at: Clock.at(8))
    XCTAssertEqual(watch.snapshot?.quietSince, Clock.at(6), "the next whole look matches the last whole one")
    XCTAssertTrue(isQuiet(watch, now: 8, readThrough: 8))
  }

  /// ⟲ CT-176 (review-ct176 SHOULD-2): a look that shows no marker and no spinner proves nothing. An idle lead draws no
  /// spinner, so after the marker dropped the proof, scrolling back down leaves the rule closed until the lead's next
  /// turn — the scrolled words rest on this.
  func testAMarkerClearedLookWithNoSpinnerProvesNothing() throws {
    var watch = try afterATurn()
    XCTAssertTrue(isQuiet(watch, now: 8, readThrough: 6), "proven before the marker")
    let marker = String(repeating: " ", count: 48) + "Jump to bottom (click) ↓"
    let row = "  ◯ v1o-mate  v1o mate" + String(repeating: " ", count: 76) + "7s · ↓ 67.6k tokens"
    let scrolled = try V1oScreenFixture.screen("A120 a12").replacing([30: marker, 39: row]).inView()
    watch = watch.looking(at: scrolled, session: session, fedThrough: 7, at: Clock.at(7))
    XCTAssertFalse(isQuiet(watch, now: 30, readThrough: 7), "the marker drops the proof")
    for tick in 8...30 { watch = watch.looking(at: try idle(tick: tick), session: session, fedThrough: UInt64(tick), at: Clock.at(Double(tick))) }
    XCTAssertFalse(isQuiet(watch, now: 40, readThrough: 30), "marker gone, no spinner: still no proof")
    watch = watch.looking(at: try turn(31), session: session, fedThrough: 31, at: Clock.at(31))
    watch = watch.looking(at: try idle(tick: 32), session: session, fedThrough: 32, at: Clock.at(32))
    XCTAssertTrue(isQuiet(watch, now: 40, readThrough: 32), "the lead's next turn proves it again")
  }

  /// ⟲ A look with no box CommandOS can vouch for (a dialog, the focused list) is a change, and the rule stays closed
  /// until the box is back and quiet for a second.
  func testABoxlessLookIsAChange() throws {
    var watch = try afterATurn()
    watch = watch.looking(at: try screen("C120 k01-down"), session: session, fedThrough: 7, at: Clock.at(7))
    XCTAssertNil(watch.snapshot?.quietSince)
    XCTAssertFalse(isQuiet(watch, now: 30, readThrough: 7))
    watch = watch.looking(at: try idle(tick: 8), session: session, fedThrough: 8, at: Clock.at(8))
    XCTAssertEqual(watch.snapshot?.quietSince, Clock.at(8))
  }

  /// ⟲ review-cl5d S2: the rows count only when the view drew every frame the monitor read — any frame, a cursor move
  /// or a scroll as much as text. A frame read past the last look's holds the rule closed.
  func testAFrameReadAndNotDrawnHoldsTheRuleClosed() throws {
    let watch = try afterATurn()
    XCTAssertEqual(watch.snapshot?.drawnThrough, 6)
    XCTAssertTrue(isQuiet(watch, now: 8, readThrough: 6))
    XCTAssertTrue(isQuiet(watch, now: 8, readThrough: 5))
    XCTAssertFalse(isQuiet(watch, now: 8, readThrough: .some(nil)), "the monitor read nothing yet: fail closed (review-cl5b MUST-2)")
    XCTAssertFalse(isQuiet(watch, now: 8, readThrough: 7))
  }

  // MARK: The flow's bottom

  /// ⟲ review-cl5d M2: quiet lead rows count only once a look proved the flow sits at its bottom. Never-proved — a
  /// pane whose lead has had no turn on screen, or whose turn always had a tip under its spinner — keeps the byte rule.
  func testQuietRowsCountOnlyAtAProvenBottom() throws {
    var unproved = ClaudeLeadRegionWatch()
    for tick in 1...5 { unproved = unproved.looking(at: try idle(tick: tick), session: session, fedThrough: UInt64(tick), at: Clock.at(Double(tick))) }
    XCTAssertEqual(unproved.snapshot?.quietSince, Clock.at(1))
    XCTAssertEqual(isAtBottom(unproved), false)
    XCTAssertFalse(isQuiet(unproved, now: 9))
    XCTAssertEqual(isAtBottom(try afterATurn()), true)
  }

  /// ⟲ An owner input that may scroll ends the proof. A look at a frame read less than `scrollSettleSeconds` after it
  /// proves nothing (the frame may predate Claude's redraw); one read later proves it again.
  func testAScrollInputEndsTheProofUntilALaterTurnProvesItAgain() throws {
    var watch = try afterATurn()
    watch = watch.notingInput(.anywhere, at: Clock.at(10))
    XCTAssertEqual(isAtBottom(watch), false)
    XCTAssertFalse(isQuiet(watch, now: 12))
    watch = watch.looking(at: try turn(11), session: session, fedThrough: 7, at: Clock.at(10.9))
    XCTAssertEqual(isAtBottom(watch), false, "read 0.9 s after the input")
    watch = watch.looking(at: try turn(12), session: session, fedThrough: 8, at: Clock.at(11))
    XCTAssertEqual(isAtBottom(watch), true, "read 1 s after the input")
    XCTAssertEqual(ClaudeLeadRegionWatch.scrollSettleSeconds, DraftTracker.boxSettleSeconds)
  }

  /// ⟲ corc's GO (lane-v1p): an input proven harmless on 2.1.303 — Esc, an arrow, a click — ends the proof only where
  /// the scroll inputs are unproven (the strict list, 2.1.302); one that may scroll anywhere — the wheel up, Page Up,
  /// anything unclassified — ends it on every version.
  func testAnInputProvenHarmlessEndsTheProofOnlyOnTheStrictList() throws {
    let proven = try afterATurn().notingInput(.unlessProven, at: Clock.at(10))
    XCTAssertEqual(isAtBottom(proven, isScrollInputProven: true), true)
    XCTAssertEqual(isAtBottom(proven, isScrollInputProven: false), false)
    let wheel = proven.notingInput(.anywhere, at: Clock.at(11))
    XCTAssertEqual(isAtBottom(wheel, isScrollInputProven: true), false)
    XCTAssertEqual(isAtBottom(wheel, isScrollInputProven: false), false)
    let older = try afterATurn().notingInput(.anywhere, at: Clock.at(20)).notingInput(.unlessProven, at: Clock.at(15))
    XCTAssertEqual(older.snapshot?.scrollInputAt, Clock.at(20), "an input read late never moves the newest back")
    XCTAssertEqual(older.snapshot?.strictScrollInputAt, Clock.at(20))
  }

  /// ⟲ R26 (corc's GO): a resize ends the proof — a look at another size — though Claude keeps its bottom across one
  /// (lane-v1p Z9): tiled panes resize whenever the grid changes, and the next turn proves it again.
  func testAResizeEndsTheProof() throws {
    var watch = try afterATurn()
    let narrower = try V1oScreenFixture.screen("A80 a05").inView()
    watch = watch.looking(at: narrower, session: session, fedThrough: 7, at: Clock.at(7))
    XCTAssertEqual(isAtBottom(watch), false)
    watch = watch.looking(at: try V1oScreenFixture.screen("A80 b02").inView(), session: session, fedThrough: 8, at: Clock.at(8))
    XCTAssertEqual(isAtBottom(watch), true, "a turn at the new size proves it again")
  }

  /// ⟲ review-cl5b MUST-1: a whole look that SHOWS the flow off its bottom ends the proof — Claude may not follow its
  /// output back down on its own (auto-scroll off; a read starved past the settle after a wheel-up) — and so does a look
  /// at another conversation (a teammate's view, reached by keys proven harmless). Real 2.1.303 frames too: a proof at
  /// the bottom (lane-v1p Z7), then Claude's own frame one row up (Z6), with no input noted.
  func testALookThatShowsTheFlowOffItsBottomEndsTheProof() throws {
    let marker = String(repeating: " ", count: 48) + "Jump to bottom (click) ↓"
    let scrolled = try V1oScreenFixture.screen("A120 a12").replacing([30: marker]).inView()
    let marked = try afterATurn().looking(at: scrolled, session: session, fedThrough: 7, at: Clock.at(7))
    XCTAssertEqual(isAtBottom(marked, isScrollInputProven: true), false)
    let mate = try afterATurn().looking(at: try screen("C120 k04-yy"), session: session, fedThrough: 7, at: Clock.at(7))
    XCTAssertEqual(isAtBottom(mate, isScrollInputProven: true), false)
    let bottom = try V1pScreenFixture.screen("Z7-120-r1 z7-scrolled-cr").inView()
    var real = ClaudeLeadRegionWatch().looking(at: bottom, session: session, fedThrough: 1, at: Clock.at(1))
    XCTAssertEqual(isAtBottom(real, isScrollInputProven: true), true)
    real = real.looking(at: try V1pScreenFixture.screen("Z6-120-r1 z6-up1").inView(), session: session, fedThrough: 2, at: Clock.at(2))
    XCTAssertEqual(isAtBottom(real, isScrollInputProven: true), false)
    let idle = try afterATurn().looking(at: try idle(tick: 7), session: session, fedThrough: 7, at: Clock.at(7))
    XCTAssertEqual(isAtBottom(idle, isScrollInputProven: true), true, "an idle main look with no marker keeps it")
  }

  /// ⟲ R27: a look with no box ends the proof too — a dialog, the transcript view, Rewind, the history panel: the next
  /// proof must come from the box's own view again.
  func testABoxlessLookEndsTheProof() throws {
    var watch = try afterATurn()
    watch = watch.looking(at: try screen("B120 after-f1-left"), session: session, fedThrough: 7, at: Clock.at(7))
    watch = watch.looking(at: try idle(tick: 8), session: session, fedThrough: 8, at: Clock.at(8))
    XCTAssertEqual(isAtBottom(watch), false)
  }

  // MARK: The PTY session

  /// ⟲ review-cl5d S2, R14: frame numbers restart per PTY session, so a look at another session's frame starts the
  /// watch over — no proof, no quiet time, its own last frame.
  func testAnotherSessionStartsTheWatchOver() throws {
    let other = UUID(uuidString: "00000000-0000-4000-8000-00000000c15c")!
    var watch = try afterATurn()
    for tick in 7...9 { watch = watch.looking(at: try idle(tick: tick), session: session, fedThrough: UInt64(tick), at: Clock.at(Double(tick))) }
    watch = watch.looking(at: try idle(tick: 1), session: other, fedThrough: 2, at: Clock.at(10))
    XCTAssertEqual(watch.snapshot?.sessionID, other)
    XCTAssertEqual(watch.snapshot?.drawnThrough, 2)
    XCTAssertEqual(watch.snapshot?.quietSince, Clock.at(10))
    XCTAssertEqual(isAtBottom(watch), false)
  }
}
