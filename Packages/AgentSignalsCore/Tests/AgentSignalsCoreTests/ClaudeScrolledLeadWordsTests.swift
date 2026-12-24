import Foundation
import XCTest
@testable import AgentSignalsCore

/// CT-176 (owner words, 2026-10-22): a Claude lead held because the owner scrolled its pane up says so. The words
/// change; whether a write holds never does.
final class ClaudeScrolledLeadWordsTests: XCTestCase {
  private let session = UUID(uuidString: "00000000-0000-4000-8000-00000000c176")!
  static let words = "This session was scrolled up, so its messages wait for its next turn."
  static let handoffWords = "This session was scrolled up, so its handoff waits for its next turn."

  /// The teammates' ticker printed at 29.8 s: the byte rule reads the pane busy. Its last frame is 30.
  private func ticking() -> TerminalModeTracker {
    TerminalModeTracker.readyForPaste(lastOutput: 4)
      .feeding(Data("29s · ↓ 67.6k tokens".utf8), at: Clock.at(29.8), sequence: 30)
  }

  private func region(isScrolledUp: Bool, isAtBottom: Bool = false) -> LeadRegionReading {
    LeadRegionReading(drawnThrough: 30, quietSince: Clock.at(20), isAtBottom: isAtBottom, isScrolledUp: isScrolledUp)
  }

  private func holds(
    _ kind: WriteKind, leadRegion: LeadRegionReading?, terminal: TerminalModeTracker? = nil,
    machine: AgentInputStateMachine = .claudeAtPrompt(), checkpoint: VerdictCheckpoint = .beforePaste,
    claudeBox: ClaudeBoxLook? = nil
  ) -> [InjectionHold] {
    let context = VerdictContext(
      writeGate: .allowed, terminal: terminal ?? ticking(), claudeBox: claudeBox, claudeView: .main, leadRegion: leadRegion,
      codexScreen: .mainConversation)
    return machine.injectionVerdict(for: kind, checkpoint: checkpoint, now: Clock.at(30), context: context).holds
  }

  func testTheOwnerWords() {
    XCTAssertEqual(InjectionHold.leadScrolledUp.text, Self.words)
    XCTAssertEqual(InjectionHold.recentOutput.text, "The session is still printing.")
  }

  /// A scrolled lead's message hold says "scrolled up"; real output keeps "still printing".
  func testAScrolledLeadsMessageHoldHasTheNewWords() {
    for kind in [WriteKind.message, .deliverNow] {
      XCTAssertEqual(holds(kind, leadRegion: region(isScrolledUp: true)), [.leadScrolledUp], "\(kind)")
      XCTAssertEqual(holds(kind, leadRegion: region(isScrolledUp: false)), [.recentOutput], "\(kind)")
      XCTAssertEqual(holds(kind, leadRegion: nil), [.recentOutput], "\(kind): no reading")
    }
  }

  /// Continue keeps today's words.
  func testContinueKeepsTodaysWords() {
    XCTAssertEqual(holds(.continuePrompt, leadRegion: region(isScrolledUp: true)), [.recentOutput])
  }

  /// The handoff request says it is the hand-off that waits (owner words, 2026-10-22), in the rotation's own reason.
  func testAScrolledLeadsHandoffHasItsOwnWords() {
    XCTAssertEqual(holds(.handoffRequest, leadRegion: region(isScrolledUp: true)), [.leadScrolledUpForHandoff])
    XCTAssertEqual(holds(.handoffRequest, leadRegion: region(isScrolledUp: false)), [.recentOutput])
    XCTAssertEqual(
      InjectionHold.leadScrolledUpForHandoff.text,
      Self.handoffWords)
  }

  /// The decision does not move: a scrolled lead holds exactly when the same lead not scrolled holds, whatever the
  /// output and the write kind. Only the hold's name differs.
  func testTheDeliverOrHoldDecisionIsTheSameScrolledOrNot() {
    let quietBytes = TerminalModeTracker.readyForPaste(lastOutput: 4)
    let cases: [(String, TerminalModeTracker?, Bool)] = [
      ("ticker, off bottom", nil, false), ("ticker, bottom proven", nil, true), ("quiet bytes", quietBytes, false),
    ]
    let looks: [(String, ClaudeBoxLook?)] = [("no look", nil), ("empty box", ClaudeBoxLook(box: .empty, at: Clock.at(29)))]
    let checkpoints: [VerdictCheckpoint] = [.beforePaste, .beforeBody, .beforeEnter]
    for (name, terminal, isAtBottom) in cases {
      for (lookName, look) in looks {
        for checkpoint in checkpoints {
          for kind in WriteKind.allCases {
            let scrolled = holds(
              kind, leadRegion: region(isScrolledUp: true, isAtBottom: isAtBottom), terminal: terminal, checkpoint: checkpoint,
              claudeBox: look)
            let plain = holds(
              kind, leadRegion: region(isScrolledUp: false, isAtBottom: isAtBottom), terminal: terminal, checkpoint: checkpoint,
              claudeBox: look)
            XCTAssertEqual(scrolled.isEmpty, plain.isEmpty, "\(name) \(lookName) \(checkpoint) \(kind)")
            XCTAssertEqual(scrolled.count, plain.count, "\(name) \(lookName) \(checkpoint) \(kind)")
          }
        }
      }
    }
    XCTAssertEqual(holds(.message, leadRegion: region(isScrolledUp: true), terminal: quietBytes), [], "quiet bytes deliver")
  }

  /// Codex has no scrolled marker: its hold never changes words.
  func testCodexKeepsItsWords() {
    let codex = AgentInputStateMachine(subscription: .codexPersonal, generation: 1)
    let context = VerdictContext(
      writeGate: .allowed, terminal: ticking(), leadRegion: region(isScrolledUp: true), codexScreen: .mainConversation)
    XCTAssertFalse(codex.injectionVerdict(for: .message, now: Clock.at(30), context: context).holds.contains(.leadScrolledUp))
  }

  // MARK: The look

  private let marker = String(repeating: " ", count: 48) + "Jump to bottom (click) ↓"

  /// An idle lead with a busy teammate (V1o A120 a12), its ticker at `seconds`; `extra` replaces rows.
  private func idle(tick seconds: Int, replacing extra: [Int: String] = [:]) throws -> PaneScreen {
    let row = "  ◯ v1o-mate  v1o mate" + String(repeating: " ", count: 76) + "\(seconds)s · ↓ 67.6k tokens"
    var rows = extra
    rows[39] = rows[39] ?? row
    return try V1oScreenFixture.screen("A120 a12").replacing(rows).inView()
  }

  /// The lead's turn (V1o A120 b02): the spinner on the flow's last row proves the bottom.
  private func turn(_ seconds: Int) throws -> PaneScreen {
    try V1oScreenFixture.screen("A120 b02").replacing([30: "✢ Slithering… (\(seconds)s · ↓ 83 tokens)"]).inView()
  }

  private func afterATurn() throws -> ClaudeLeadRegionWatch {
    var watch = ClaudeLeadRegionWatch()
    for second in 1...5 {
      watch = watch.looking(at: try turn(second), session: session, fedThrough: UInt64(second), at: Clock.at(Double(second)))
    }
    return watch.looking(at: try idle(tick: 6), session: session, fedThrough: 6, at: Clock.at(6))
  }

  private func scrolledWatch() throws -> ClaudeLeadRegionWatch {
    try afterATurn().notingInput(.anywhere, at: Clock.at(10)).looking(
      at: try idle(tick: 11, replacing: [30: marker]), session: session, fedThrough: 11, at: Clock.at(11))
  }

  private func watchHolds(
    _ watch: ClaudeLeadRegionWatch, _ kind: WriteKind = .message, checkpoint: VerdictCheckpoint = .beforePaste,
    claudeBox: ClaudeBoxLook? = nil
  ) -> [InjectionHold] {
    let context = VerdictContext(
      writeGate: .allowed, terminal: ticking(), claudeBox: claudeBox, claudeView: .main,
      leadRegion: watch.snapshot?.reading(isScrollInputProven: true), codexScreen: .mainConversation)
    return AgentInputStateMachine.claudeAtPrompt()
      .injectionVerdict(for: kind, checkpoint: checkpoint, now: Clock.at(30), context: context).holds
  }

  /// The marker on its own row drops the proof and sets the words; they stay while the owner scrolls back down (an
  /// idle lead draws no spinner, so no look proves the bottom again) until a spinner look takes the proof.
  func testTheWordsStayUntilTheProofIsTakenAgain() throws {
    var watch = try scrolledWatch()
    XCTAssertEqual(watch.snapshot?.isScrolledUp, true)
    XCTAssertEqual(watchHolds(watch), [.leadScrolledUp])
    watch = watch.notingInput(.anywhere, at: Clock.at(12))
    for tick in 14...30 {
      watch = watch.looking(at: try idle(tick: tick), session: session, fedThrough: UInt64(tick), at: Clock.at(Double(tick)))
    }
    XCTAssertEqual(watch.snapshot?.isScrolledUp, true, "marker gone, no spinner: nothing proved the bottom")
    XCTAssertEqual(watchHolds(watch), [.leadScrolledUp], "still held, still the scrolled words")
    watch = watch.looking(at: try turn(31), session: session, fedThrough: 31, at: Clock.at(31))
    XCTAssertEqual(watch.snapshot?.isScrolledUp, false, "the lead's next turn proves the bottom")
  }

  /// A reply, or an agent's description under the box, that reads like the marker holds (fail closed) but is no
  /// scroll: today's words.
  func testMarkerLikeTextOnAnotherRowKeepsTodaysWords() throws {
    var reply = try afterATurn()
    var list = try afterATurn()
    let mate = "  ◯ v1o-mate  triage 2 new messages" + String(repeating: " ", count: 62) + "9s · ↓ 67.6k tokens"
    for tick in 7...30 {
      let t = UInt64(tick)
      let now = Clock.at(Double(tick))
      reply = reply.looking(
        at: try idle(tick: tick, replacing: [12: "⏺ Done. You have 3 new messages from the team."]), session: session, fedThrough: t, at: now)
      list = list.looking(at: try idle(tick: tick, replacing: [39: mate]), session: session, fedThrough: t, at: now)
    }
    XCTAssertEqual(reply.snapshot?.isScrolledUp, false)
    XCTAssertEqual(list.snapshot?.isScrolledUp, false)
    XCTAssertEqual(watchHolds(reply), [.recentOutput], "a reply that says 3 new messages still holds, in today's words")
    XCTAssertEqual(watchHolds(list), [.recentOutput], "a teammate's description still holds, in today's words")
  }

  /// Another cause takes the proof's drop over: a resize, a look with no box, a teammate's view, a new session.
  func testAnotherCauseTakesTheWordsOver() throws {
    let scrolled = try scrolledWatch()
    // The same lead in a 58x24 view (V1o K58 k18) with its spinner row replaced: whole, usable, off no marker, no proof.
    let narrow = try V1oScreenFixture.screen("K58 k18").replacing([14: "⏺ done"]).inView()
    XCTAssertFalse(ClaudeLeadRegion.showsOffBottom(narrow))
    let resized = scrolled.looking(at: narrow, session: session, fedThrough: 12, at: Clock.at(12))
    XCTAssertNotNil(resized.snapshot?.quietSince, "a usable look")
    XCTAssertEqual(resized.snapshot?.isScrolledUp, false, "a resize")
    let boxless = scrolled.looking(
      at: try V1oScreenFixture.screen("C120 k01-down").inView(), session: session, fedThrough: 12, at: Clock.at(12))
    XCTAssertEqual(boxless.snapshot?.isScrolledUp, false, "no box")
    let teammate = scrolled.looking(
      at: try V1oScreenFixture.screen("C120 k04-yy").inView(), session: session, fedThrough: 12, at: Clock.at(12))
    XCTAssertEqual(teammate.snapshot?.isScrolledUp, false, "a teammate's view")
    let other = scrolled.looking(at: try idle(tick: 12), session: UUID(), fedThrough: 1, at: Clock.at(12))
    XCTAssertEqual(other.snapshot?.isScrolledUp, false, "a new session")
  }

  func testAHalfDrawnLookChangesNothing() throws {
    let watch = try scrolledWatch().looking(
      at: try idle(tick: 12).inView(redrawing: true), session: session, fedThrough: 12, at: Clock.at(12))
    XCTAssertEqual(watch.snapshot?.isScrolledUp, true)
  }

  // MARK: What the words never touch

  /// The scrolled hold is rule 4's: an empty-box look answers no scrolled hold for a message (it answers the typing
  /// holds only), and the handoff's reads plain `recentOutput` there as before.
  func testAnEmptyBoxLookDoesNotAnswerTheScrolledHold() throws {
    let watch = try scrolledWatch()
    let empty = ClaudeBoxLook(box: .empty, at: Clock.at(29))
    XCTAssertEqual(watchHolds(watch, .message, claudeBox: empty), [.leadScrolledUp])
    XCTAssertEqual(watchHolds(watch, .handoffRequest, claudeBox: empty), [.leadScrolledUpForHandoff])
    // The same lead never scrolled, quiet at its proven bottom: the region rule lets it in. Scrolled, every kind that
    // stands on the empty box's look holds the same way it holds without that look.
    var plain = try afterATurn()
    for tick in 7...30 {
      plain = plain.looking(at: try idle(tick: tick), session: session, fedThrough: UInt64(tick), at: Clock.at(Double(tick)))
    }
    for kind in WriteKind.withNoLimitStanding {
      XCTAssertEqual(watchHolds(plain, kind), [], "\(kind): a quiet lead at its proven bottom takes the write")
      XCTAssertFalse(watchHolds(try scrolledWatch(), kind, claudeBox: empty).isEmpty, "\(kind): scrolled holds")
    }
  }

  /// A teammate's view that shows the marker on its own flow row is no scroll of the lead: back on the main view, the
  /// words are today's.
  func testAScrolledTeammateViewLeavesNoWordsOnTheMainView() throws {
    var watch = try afterATurn()
    let mate = try V1oScreenFixture.screen("C120 k04-yy").replacing([30: marker]).inView()
    watch = watch.looking(at: mate, session: session, fedThrough: 7, at: Clock.at(7))
    XCTAssertEqual(watch.snapshot?.isScrolledUp, false, "the teammate view's own marker")
    for tick in 8...20 {
      watch = watch.looking(at: try idle(tick: tick), session: session, fedThrough: UInt64(tick), at: Clock.at(Double(tick)))
    }
    XCTAssertEqual(watch.snapshot?.isScrolledUp, false)
    XCTAssertFalse(watchHolds(watch).contains(.leadScrolledUp))
  }

  /// Deliver Now types through a rotation's input lock for no write kind, at no checkpoint: it skips the typing rule
  /// and the breaker only (the HelpCore pin counts the tokens; this holds the behavior).
  func testDeliverNowNeverWritesThroughTheInputLock() {
    for kind in WriteKind.allCases {
      for checkpoint in [VerdictCheckpoint.beforePaste, .beforeBody, .beforeEnter] {
        let context = VerdictContext(
          writeGate: .allowed, terminal: .readyForPaste(lastOutput: 4), isInputLocked: true, claudeView: .main,
          codexScreen: .mainConversation)
        let verdict = AgentInputStateMachine.claudeAtPrompt()
          .injectionVerdict(for: kind, checkpoint: checkpoint, now: Clock.at(30), context: context)
        XCTAssertTrue(verdict.holds.contains(.inputLocked), "\(kind) \(checkpoint)")
      }
    }
  }

  /// Rule 4 holds before the paste only: the later checks of a write in flight never see the scrolled hold.
  func testTheScrolledHoldIsBeforePasteOnly() throws {
    let watch = try scrolledWatch()
    for kind in WriteKind.withNoLimitStanding {
      for checkpoint in [VerdictCheckpoint.beforeBody, .beforeEnter] {
        XCTAssertEqual(watchHolds(watch, kind, checkpoint: checkpoint), [], "\(kind) \(checkpoint)")
      }
    }
  }
}
