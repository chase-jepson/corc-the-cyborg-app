import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// lane-paste (headed QA 2026-10-11): in a tiled pane of 57 to 59 columns CommandOS pasted a message and
/// never pressed Enter, 6 of 6. Claude draws by cell diff, so the pane's byte stream is not its screen:
/// where the body's placeholder wraps, the "a" of "[Pasted" is never sent. For a Claude pane with a screen
/// both guards now read the echo from the screen alone (`ScreenEcho`); the output rule speaks only for a
/// pane with no screen. Every case runs on Claude 2.1.296's own bytes and screens
/// (`ClaudePasteEchoFixture`), through the real `BodyGuard` and `EnterGuard`.
final class ClaudePasteEchoTests: XCTestCase {
  private typealias Captured = ClaudePasteEchoFixture

  private let enter = EnterGuard.Decision.sendEnter(Data([0x0D]))
  // The screen rule's reasons.
  private let lineMissing = "The pasted line did not show on this session's screen."
  private let bodyMissing = "The pasted message body did not show on this session's screen."
  private let notOnlyOurs = "This session's input box holds more than Corc pasted."
  private let notWhole = "This session's input box does not show all that Corc pasted."
  private let notWholeSmallPane = "Corc couldn't see all it pasted: this session's pane is under 58 columns or under 24 rows."
  private let otherMode = "This session's input box is not at its plain prompt."
  private let notAlternate = "Corc can't read this session's screen: Claude is not on its full screen."
  private let notEmptyBefore = "This session's input box was not empty when Corc pasted."
  private let notSeenBefore = "Corc could not see this session's input box before it pasted."
  // The output rule's reasons (a pane with no screen).
  private let outputLineMissing = "The pasted line did not show in the session."
  private let outputBodyMissing = "The pasted message body did not show in the session."

  /// Claude draws a no-break space after its prompt mark.
  private func plain(_ row: String) -> String {
    row.replacingOccurrences(of: "\u{A0}", with: " ")
  }

  /// Which look at the box before write 1a a decision gets.
  private enum BoxLook {
    /// The capture's own screen of that moment.
    case own
    case given(ScreenEcho.Before?)
  }

  private func screen(_ capture: String, _ moment: String) throws -> PaneScreen {
    try Captured.screen(Captured.point(capture, nil, moment))
  }

  private func screen(_ capture: String, _ delivery: String, _ moment: String) throws -> PaneScreen {
    try Captured.screen(Captured.point(capture, delivery, moment))
  }

  /// The box before write 1a, on the delivery's own screen of that moment.
  private func before(_ capture: String, _ delivery: String? = nil) throws -> ScreenEcho.Before {
    ScreenEcho.before(on: try Captured.screen(Captured.point(capture, delivery, "before")))
  }

  private func look(_ box: BoxLook, _ capture: String, _ delivery: String?) throws -> ScreenEcho.Before? {
    switch box {
    case .own: return try before(capture, delivery)
    case .given(let look): return look
    }
  }

  private func bodyDecision(
    _ capture: String, _ delivery: String? = nil, kind: WriteKind = .message, id: String? = nil, screen: PaneScreen?,
    terminal: TerminalModeTracker? = nil, box: BoxLook = .own
  ) throws -> BodyGuard.Decision {
    let captured = try Captured.terminal(capture, delivery: delivery, through: "line")
    return BodyGuard.decide(
      machine: .claudeAtPrompt(), kind: kind, injection: try Captured.write(kind: kind, id: id).injection,
      lineStartedAt: Clock.at(10), lineMark: captured.before.mark, now: Clock.at(10.2),
      context: openContext(terminal: terminal ?? captured.after), screen: screen, boxBefore: try look(box, capture, delivery))
  }

  private func enterDecision(
    _ capture: String, _ delivery: String? = nil, kind: WriteKind = .message, id: String? = nil, screen: PaneScreen?,
    terminal: TerminalModeTracker? = nil, box: BoxLook = .own
  ) throws -> EnterGuard.Decision {
    let captured = try Captured.terminal(capture, delivery: delivery, through: "whole")
    return EnterGuard.decide(
      machine: .claudeAtPrompt(), kind: kind, injection: try Captured.write(kind: kind, id: id).injection,
      pasteStartedAt: Clock.at(10), pasteMark: captured.before.mark, now: Clock.at(10.5),
      context: openContext(terminal: terminal ?? captured.after), screen: screen, boxBefore: try look(box, capture, delivery))
  }

  private func reading(
    _ part: ScreenEcho.Part, _ capture: String, _ moment: String, takesTextBefore: Bool = false
  ) throws -> ScreenEcho.Reading {
    ScreenEcho.read(part, of: try Captured.write().injection, on: try screen(capture, moment), takesTextBefore: takesTextBefore)
  }

  private func reading(
    _ part: ScreenEcho.Part, _ capture: String, _ delivery: String, _ moment: String, takesTextBefore: Bool = false,
    id: String? = nil
  ) throws -> ScreenEcho.Reading {
    ScreenEcho.read(
      part, of: try Captured.write(id: id).injection, on: try screen(capture, delivery, moment), takesTextBefore: takesTextBefore)
  }

  // MARK: Our paste, wherever the whole of it shows

  /// ⟲ R1: the body goes after the screen showed the line, and the Enter after it showed the line and the
  /// placeholder — in every pane whose box holds the whole write: 115x40 down to 30x40, and the short ones
  /// 80x18 and 58x22. At 58x40, 58x22 and 40x40 the output rule withholds this very write.
  func testTheEnterGoesWhereverTheWholeWriteShows() throws {
    let write = try Captured.write()
    for name in Captured.wholeCaptures {
      XCTAssertEqual(try before(name), .empty, name)
      XCTAssertEqual(try reading(.line, name, "before"), .notShown, name)
      XCTAssertEqual(try reading(.line, name, "line"), .ours, name)
      XCTAssertEqual(try reading(.whole, name, "line"), .lineOnly, name)
      XCTAssertEqual(try reading(.whole, name, "whole"), .ours, name)
      XCTAssertEqual(try bodyDecision(name, screen: try screen(name, "line")), .sendBody(write.injection.bodyWrite!), name)
      XCTAssertEqual(try enterDecision(name, screen: try screen(name, "line")), .withhold(bodyMissing), name)
      XCTAssertEqual(try enterDecision(name, screen: try screen(name, "whole")), enter, name)
    }
  }

  /// ⟲ The proven floor: the longest preface the builder makes (a 60-character sender, a 24-digit id; 299
  /// characters) and its placeholder show whole at 58x24 — 7 rows in Claude's box.
  func testTheLongestPrefaceShowsWholeAt58By24() throws {
    let capture = try Captured.capture("long-w58x24")
    XCTAssertEqual([capture.columns, capture.rows], [ScreenEcho.provenColumns, ScreenEcho.provenRows])
    XCTAssertEqual([ScreenEcho.provenColumns, ScreenEcho.provenRows], [58, 24])
    let write = try Captured.write(id: capture.id, sender: capture.sender)
    XCTAssertEqual(write.injection.line.text.utf16.count, 299)
    XCTAssertEqual(write.injection.line.text.utf16.count, PromptLine.maxPrefaceCharacters - 1)
    let whole = try screen("long-w58x24", "whole")
    XCTAssertEqual(try before("long-w58x24"), .empty)
    XCTAssertEqual(ScreenEcho.read(.whole, of: write.injection, on: whole, takesTextBefore: false), .ours)
    XCTAssertEqual(whole.rows[20], "  text #1 +3 lines]")
    XCTAssertEqual(plain(whole.rows[14]), "❯ CommandOS message A1B2C3D4E5F60718A1B2C3D4 from")
  }

  /// ⟲ review-paste's clean delivery (id 1111222233334444) into an empty box: whole at 80x20, cut off at
  /// 58x20.
  func testACleanDeliveryShowsWholeAt80By20AndNotAt58By20() throws {
    let id = Captured.leftoverID
    XCTAssertEqual(try before("leftover-w80x20", "left"), .empty)
    XCTAssertEqual(try reading(.whole, "leftover-w80x20", "left", "whole", id: id), .ours)
    XCTAssertEqual(try enterDecision("leftover-w80x20", "left", id: id, screen: try screen("leftover-w80x20", "left", "whole")), enter)
    XCTAssertEqual(try before("leftover-w58x20", "left"), .empty)
    XCTAssertEqual(try reading(.whole, "leftover-w58x20", "left", "whole", id: id), .notWhole(columns: 58, rows: 20))
  }

  /// ⟲ The bug, on the captured bytes: the output rule (the only rule on aecd551a; now the rule of a pane
  /// with no screen) withholds the Enter wherever the body paste made the box grow or scroll, and only
  /// there. Its reason has its own code.
  func testWithNoScreenTheOutputRuleMissesTheEchoWhereTheBoxGrew() throws {
    for name in Captured.cleanCaptures {
      let decision = try enterDecision(name, screen: nil)
      XCTAssertEqual(decision, Captured.streamMisses.contains(name) ? .withhold(outputBodyMissing) : enter, name)
    }
    XCTAssertEqual(WithholdCode.of(outputBodyMissing), .outputBodyMissing)
    XCTAssertEqual(WithholdCode.of(bodyMissing), .screenBodyMissing)
  }

  /// ⟲ The hole itself, at the QA pane's wrap: Claude draws `[P`, skips the cell that already holds an
  /// "a", and draws `sted`.
  func testTheStreamAtTheQAWidthReadsPsted() throws {
    let terminal = try Captured.terminal("w58x40", through: "whole")
    let shown = PasteEcho.flattened(try XCTUnwrap(terminal.after.visibleText(since: terminal.before.mark)))
    XCTAssertTrue(shown.contains("a1b2c3d4e5f60718.[pstedtext#1+3lines]"), shown)
    XCTAssertFalse(shown.contains("[pastedtext#"), shown)
    let rows = try screen("w58x40", "whole").rows
    XCTAssertEqual(rows[35], "  when done, call ack_message A1B2C3D4E5F60718.[Pasted")
    XCTAssertEqual(rows[36], "  text #1 +3 lines]")
  }

  // MARK: One rule speaks

  /// ⟲ The line's echo can have the same hole (a cell of its id skipped): the body is handed out on the
  /// screen's word. With no screen, the output rule withholds it.
  func testTheLineStepReadsTheScreen() throws {
    let write = try Captured.write()
    let start = try Captured.terminal("w58x40", through: "line").before
    let id = try Captured.messageID()
    let holed = start.feeding(
      Data("❯ CommandOS message \(id.prefix(8))\u{1B}[1C\(id.dropFirst(9)) from".utf8), at: Clock.at(10.1))
    XCTAssertEqual(
      try bodyDecision("w58x40", screen: try screen("w58x40", "line"), terminal: holed), .sendBody(write.injection.bodyWrite!))
    XCTAssertEqual(try bodyDecision("w58x40", screen: nil, terminal: holed), .withhold(outputLineMissing))
  }

  /// ⟲ Ruling 6: with a screen, the output is never asked. The output of these panes shows both pastes
  /// (with no screen each gets its Enter); a screen that still shows the empty box holds everything back.
  func testAScreenThatShowsNothingHoldsEverythingBackWhateverTheOutputSays() throws {
    for name in ["w115x40", "w80x40", "w56x40"] {
      let empty = try screen(name, "before")
      XCTAssertEqual(try bodyDecision(name, screen: nil), .sendBody(try Captured.write().injection.bodyWrite!), name)
      XCTAssertEqual(try enterDecision(name, screen: nil), enter, name)
      XCTAssertEqual(try bodyDecision(name, screen: empty), .withhold(lineMissing), name)
      XCTAssertEqual(try enterDecision(name, screen: empty), .withhold(lineMissing), name)
    }
  }

  /// A Codex pane's echo is read from its output, as before (C0b delta 1), whatever its screen shows.
  func testACodexPaneIsReadFromItsOutput() throws {
    let injection = try Captured.write().injection
    let whole = try screen("w56x40", "whole")
    let nothing = try Captured.terminal("w56x40", through: "whole").before
    let problem = { (provider: Provider) in
      EchoCheck.problem(
        .whole, of: injection, kind: .message, provider: provider, since: nothing.mark, terminal: nothing, screen: whole,
        boxBefore: .empty)
    }
    XCTAssertNil(problem(.claude))
    XCTAssertEqual(problem(.codex), outputLineMissing)
  }

  // MARK: The look before write 1a (the check stands alone)

  /// ⟲ Three facts, never one for two: empty, seen not empty, not seen — on Claude's own screens.
  func testTheBoxBeforeTheWriteIsEmptyOrNotEmptyOrNotSeen() throws {
    for name in Captured.cleanCaptures + ["w58x9", "long-w58x24"] {
      XCTAssertEqual(try before(name), .empty, name)
      for moment in ["line", "whole"] {
        XCTAssertEqual(ScreenEcho.before(on: try screen(name, moment)), name == "w58x9" ? .notSeen : .notEmpty, "\(name)-\(moment)")
      }
    }
    XCTAssertEqual(try before("named-w80x40", "named"), .empty, "under a labelled top rule")
    for (capture, delivery) in [
      ("draft-w56x40", nil), ("other-paste-w56x40", nil), ("leftover-w58x20", "new"), ("leftover-w58x20", "draft"),
      ("leftover-w80x20", "new"), ("box-cases-w80x40", "below"), ("box-cases-w80x40", "bullet"), ("box-cases-w80x40", "after"),
      ("box-cases-w80x40", "bang"), ("hidden-draft-w115x16", "hidden"),
    ] as [(String, String?)] {
      XCTAssertEqual(try before(capture, delivery), .notEmpty, Captured.point(capture, delivery, "before"))
    }
    let empty = try screen("w56x40", "before")
    XCTAssertEqual(ScreenEcho.before(on: empty.withRows([:], isRedrawing: true)), .notSeen)
    XCTAssertEqual(ScreenEcho.before(on: empty.withRows([empty.cursorRow - 1: "  some text"])), .notSeen)
    XCTAssertEqual(ScreenEcho.before(on: empty.withRows([empty.cursorRow + 1: "  some text"])), .notSeen)
    XCTAssertEqual(ScreenEcho.before(on: empty.withRows([:], cursorRow: 39, cursorColumn: 0)), .notSeen)
    XCTAssertEqual(ScreenEcho.before(on: empty.withRows([:], cursorColumn: 0)), .notEmpty, "the caret before the mark")
    // A second row, even a blank one with the caret on it, is a line break the owner typed.
    let row = empty.cursorRow
    let twoRows = empty.withRows([row + 1: "", row + 2: empty.rows[row - 1]], cursorRow: row + 1, cursorColumn: 2)
    XCTAssertEqual(ScreenEcho.before(on: twoRows), .notEmpty, "a blank second row")
  }

  /// ⟲ b6 ruling: the screen check stands alone. A box that shows exactly the write is still not the write
  /// alone unless it was seen empty right before write 1a — a draft longer than Claude's capped box scrolls
  /// out above it. Deliver Now takes the text before it, so it does not ask.
  func testTheBoxMustHaveBeenSeenEmptyBeforeTheWrite() throws {
    let name = "w56x40"
    let line = try screen(name, "line")
    let whole = try screen(name, "whole")
    XCTAssertEqual(try reading(.whole, name, "whole"), .ours)
    XCTAssertEqual(try enterDecision(name, screen: whole, box: .given(.empty)), enter)
    for (look, reason) in [(ScreenEcho.Before.notEmpty, notEmptyBefore), (.notSeen, notSeenBefore)] {
      XCTAssertEqual(try bodyDecision(name, screen: line, box: .given(look)), .withhold(reason), "\(look)")
      XCTAssertEqual(try enterDecision(name, screen: whole, box: .given(look)), .withhold(reason), "\(look)")
      XCTAssertEqual(try enterDecision(name, kind: .deliverNow, screen: whole, box: .given(look)), enter, "\(look)")
    }
    XCTAssertEqual(try enterDecision(name, screen: whole, box: .given(nil)), .withhold(notSeenBefore), "no look at all")
    XCTAssertEqual(WithholdCode.of(notEmptyBefore), .screenNotEmptyBefore)
    XCTAssertEqual(WithholdCode.of(notSeenBefore), .screenNotSeenBefore)
  }

  /// ⟲ The hidden draft, on review-paste's capture (115x16): two lines and a line break stood in the box.
  /// Claude's 3-row box then shows exactly the line, and exactly the write — a clean delivery to the eye.
  /// Only the look before write 1a tells: no body, no Enter. Deliver Now takes the draft with it.
  func testADraftThatScrolledOutAboveTheWriteGetsNoBodyAndNoEnter() throws {
    let capture = "hidden-draft-w115x16"
    let stood = try screen(capture, "hidden", "before")
    XCTAssertEqual([plain(stood.rows[10]), stood.rows[11], stood.rows[12]], ["❯ note line one", "  note line two", ""])
    XCTAssertEqual(try before(capture, "hidden"), .notEmpty)
    let whole = try screen(capture, "hidden", "whole")
    XCTAssertFalse(whole.rows.joined().contains("note line"))
    XCTAssertEqual(try reading(.line, capture, "hidden", "line"), .ours)
    XCTAssertEqual(try reading(.whole, capture, "hidden", "whole"), .ours)
    XCTAssertEqual(try bodyDecision(capture, "hidden", screen: try screen(capture, "hidden", "line")), .withhold(notEmptyBefore))
    XCTAssertEqual(try enterDecision(capture, "hidden", screen: whole), .withhold(notEmptyBefore))
    XCTAssertEqual(try enterDecision(capture, "hidden", screen: whole, box: .given(.empty)), enter, "the look before is the only fence")
    XCTAssertEqual(try enterDecision(capture, "hidden", kind: .deliverNow, screen: whole), enter)
  }

  /// ⟲ A pane that is not on the alternate screen is not read: its rows may be scrollback. Not seen before
  /// the write, never ours after it, with its own reason — for Deliver Now too.
  func testAPaneOffTheAlternateScreenIsNotRead() throws {
    let empty = try screen("w56x40", "before").withRows([:], isAlternateScreen: false)
    let whole = try screen("w56x40", "whole").withRows([:], isAlternateScreen: false)
    XCTAssertEqual(ScreenEcho.before(on: empty), .notSeen)
    XCTAssertEqual(ScreenEcho.read(.whole, of: try Captured.write().injection, on: whole, takesTextBefore: true), .notAlternate)
    for kind in [WriteKind.message, .deliverNow] {
      XCTAssertEqual(try enterDecision("w56x40", kind: kind, screen: whole), .withhold(notAlternate), "\(kind)")
    }
    XCTAssertEqual(WithholdCode.of(notAlternate), .screenNotAlternate)
  }

  /// ⟲ Blanks the owner typed before the write are not the write's (rows doctored on Claude's real 56-column
  /// screens: one blank follows the mark there). Nor is a line break before it, nor blanks after it.
  func testBlanksBeforeTheWriteAreNotOurs() throws {
    let whole = try screen("w56x40", "whole")
    let first = whole.rows[31]
    XCTAssertEqual(Array(first.prefix(3)), ["❯", "\u{A0}", "C"])
    let injection = try Captured.write().injection
    let blanks = whole.withRows([31: "❯\u{A0}  " + String(first.dropFirst(2))])
    XCTAssertEqual(ScreenEcho.read(.whole, of: injection, on: blanks, takesTextBefore: false), .notOnlyOurs)
    XCTAssertEqual(try enterDecision("w56x40", screen: blanks), .withhold(notOnlyOurs))
    XCTAssertEqual(try enterDecision("w56x40", kind: .deliverNow, screen: blanks), enter, "Deliver Now takes what is before it")
    let lineBreak = whole.withRows([29: whole.rows[30], 30: "❯\u{A0}", 31: "  " + String(first.dropFirst(2))])
    XCTAssertEqual(ScreenEcho.read(.whole, of: injection, on: lineBreak, takesTextBefore: false), .notOnlyOurs)
    let blanksAfter = whole.withRows([:], cursorColumn: whole.cursorColumn + 3)
    XCTAssertEqual(try enterDecision("w56x40", screen: blanksAfter), .withhold(lineMissing))
    let typedIntoEmpty = try screen("w56x40", "before").withRows([:], cursorColumn: 5)
    XCTAssertEqual(ScreenEcho.before(on: typedIntoEmpty), .notEmpty)
  }

  // MARK: The box's rules

  /// ⟲ A named session (review-paste's capture, `--name`): Claude writes the name into the box's top rule.
  /// The box is found under it — empty before, ours after — and a draft in it is still not ours.
  func testANamedSessionsBoxIsFoundUnderItsLabelledRule() throws {
    let capture = "named-w80x40"
    let empty = try screen(capture, "named", "before")
    XCTAssertEqual(empty.rows[35], String(repeating: "─", count: 66) + " paste-probe ─")
    XCTAssertEqual(try before(capture, "named"), .empty)
    let whole = try screen(capture, "named", "whole")
    XCTAssertEqual(whole.rows[32], empty.rows[35])
    XCTAssertEqual(try reading(.line, capture, "named", "line"), .ours)
    XCTAssertEqual(try reading(.whole, capture, "named", "whole"), .ours)
    XCTAssertEqual(
      try bodyDecision(capture, "named", screen: try screen(capture, "named", "line")),
      .sendBody(try Captured.write().injection.bodyWrite!))
    XCTAssertEqual(try enterDecision(capture, "named", screen: whole), enter)
    let draft = whole.withRows([33: "❯ my note " + String(whole.rows[33].dropFirst(2))])
    XCTAssertEqual(ScreenEcho.read(.whole, of: try Captured.write().injection, on: draft, takesTextBefore: false), .notOnlyOurs)
  }

  /// ⟲ The top rule is a run of at least 8 `─` from the row's start, ending in `─`, with at most one label.
  /// The bottom rule is `─` alone. Only the nearest ones count, the prompt mark right under the top one;
  /// a cursor on a rule's row is in no box.
  func testTheRulesOfTheBox() throws {
    let whole = try screen("w56x40", "whole")
    let run = { (count: Int) in String(repeating: "─", count: count) }
    XCTAssertEqual([whole.rows[30], whole.rows[37]], [run(56), run(56)])
    XCTAssertEqual(ScreenEcho.minimumRuleCharacters, 8)
    let tops: [(String, String, Bool)] = [
      ("a run of 8", run(8), true), ("a run of 7", run(7), false), ("one ─", run(1), false),
      ("a run of 8 and a label", run(8) + " name ─", true), ("a run of 7 and a label", run(7) + " name ─", false),
      ("a label first", " name " + run(20), false), ("a label and no ─ after it", run(20) + " name", false),
      ("two labels", run(8) + " a " + run(3) + " b ─", false),
    ]
    for (what, top, isRule) in tops {
      XCTAssertEqual(try enterDecision("w56x40", screen: whole.withRows([30: top])), isRule ? enter : .withhold(lineMissing), what)
    }
    for bottom in [run(7), run(20) + " name ─"] {
      XCTAssertEqual(try enterDecision("w56x40", screen: whole.withRows([37: bottom])), .withhold(lineMissing), bottom)
    }
    // A labelled row the agent printed higher up is not the box's: the nearest rule is.
    XCTAssertEqual(try enterDecision("w56x40", screen: whole.withRows([12: run(20) + " title ─"])), enter)
    // The nearest one above the caret with no prompt mark under it is no box at all.
    XCTAssertEqual(
      try enterDecision("w56x40", screen: whole.withRows([33: run(20) + " title ─"])), .withhold(lineMissing))
    // The cursor on a rule's row.
    let onRule = whole.withRows([39: run(56)], cursorRow: 37, cursorColumn: 0)
    XCTAssertEqual(ScreenEcho.before(on: onRule), .notSeen)
    XCTAssertEqual(ScreenEcho.read(.whole, of: try Captured.write().injection, on: onRule, takesTextBefore: false), .notShown)
  }

  // MARK: Scope — only a message is read from the screen

  /// A one-line request for `text`.
  private func handoffRequest(_ text: String, _ nonce: String) throws -> PromptInjection {
    PromptInjection(line: try PromptLine.replaying(text, marker: nonce).get())
  }

  /// ⟲ b6 ruling (review-paste S1, a regression of b48a701f), CX8e: every write but a message keeps aecd551a's
  /// rule, word for word. The rotation's handoff request is one long line; in a 20-row pane Claude's 5-row box shows
  /// only its end, at 58 and at 80 columns. Its Enter goes on the output's word, as on main, and "Continue" the same.
  /// The screen is not asked for these kinds. The captures hold an older request, so its rows here are drawn from
  /// `RotationRequest`'s own words (`RotationRequestRowsTests` checks that drawing against the captures).
  func testTheRotationsWritesAreReadFromTheOutputAsOnMain() throws {
    let nonce = "0f1e2d3c4b5a6978"
    let text = LegacyWords.request(nonce: nonce)
    let request = try handoffRequest(text, nonce)
    let next = PromptInjection(
      line: try PromptLine.replaying("CommandOS rotation \(nonce): Continue with the next step from the handoff.", marker: nonce).get())
    for capture in ["rotation-w58x20", "rotation-w80x20"] {
      for (kind, delivery, injection) in [(WriteKind.handoffRequest, "req", request), (.continuePrompt, "cont", next)] {
        let terminal = try Captured.terminal(capture, delivery: delivery, through: "whole")
        let whole = try screen(capture, delivery, "whole")
        let columns = try Captured.capture(capture).columns
        let drawn =
          kind == .handoffRequest
          ? terminal.before.feeding(Captured.cappedBoxBytes(text, columns: columns, box: 5)[...], at: Clock.at(10.1))
          : terminal.after
        let decide = { (screen: PaneScreen?, shown: TerminalModeTracker) throws -> EnterGuard.Decision in
          EnterGuard.decide(
            machine: .claudeAtPrompt(), kind: kind, injection: injection, pasteStartedAt: Clock.at(10),
            pasteMark: terminal.before.mark, now: Clock.at(10.5), context: openContext(terminal: shown), screen: screen,
            boxBefore: try self.before(capture, delivery))
        }
        XCTAssertEqual(try decide(whole, drawn), enter, "\(capture) \(kind)")
        XCTAssertEqual(try decide(nil, drawn), enter, "\(capture) \(kind)")
        // The output decides, whatever the screen shows: main's sentence when the line is not in it.
        XCTAssertEqual(try decide(whole, terminal.before), .withhold(outputLineMissing), "\(capture) \(kind)")
        XCTAssertEqual(
          BodyGuard.decide(
            machine: .claudeAtPrompt(), kind: kind, injection: injection, lineStartedAt: Clock.at(10),
            lineMark: terminal.before.mark, now: Clock.at(10.2), context: openContext(terminal: terminal.before), screen: whole),
          .noBody)
      }
      // What a screen rule would have said of the request the capture holds: only a part shows, for ever.
      let columns = try Captured.capture(capture).columns
      let held = try handoffRequest(Captured.capturedRequest(nonce: nonce), nonce)
      XCTAssertEqual(
        ScreenEcho.read(.whole, of: held, on: try screen(capture, "req", "whole"), takesTextBefore: false),
        .notWhole(columns: columns, rows: 20), capture)
    }
  }

  // MARK: A box that shows only a part (ruling 2)

  /// ⟲ Claude caps the box's height, so in a 2x2 cell (58x20), at 40x12 and at 20x40 the top of the write
  /// has scrolled out when the placeholder shows. A part never counts — not even for Deliver Now — and the
  /// reason names the pane size proven to show any message whole.
  func testABoxThatShowsOnlyAPartNeverCounts() throws {
    for name in Captured.cutOffCaptures {
      let capture = try Captured.capture(name)
      let whole = try screen(name, "whole")
      XCTAssertFalse(whole.rows.joined().contains("CommandOS"), "\(name): the first line is off the screen")
      let part = ScreenEcho.Reading.notWhole(columns: capture.columns, rows: capture.rows)
      XCTAssertEqual(try reading(.whole, name, "whole"), part, name)
      XCTAssertEqual(try reading(.whole, name, "whole", takesTextBefore: true), part, name)
      XCTAssertEqual(try enterDecision(name, screen: whole), .withhold(notWholeSmallPane), name)
      XCTAssertEqual(try enterDecision(name, kind: .deliverNow, screen: whole), .withhold(notWholeSmallPane), name)
    }
    XCTAssertEqual(WithholdCode.of(notWholeSmallPane), .screenNotWhole)
    XCTAssertEqual(WithholdCode.of(notWhole), .screenNotWhole)
  }

  /// ⟲ A part in a pane of the proven size or more (a long one-line request can do that) gets the plain
  /// sentence: the pane's size is not the reason there.
  func testAPartInALargePaneDoesNotBlameThePanesSize() throws {
    let whole = try screen("w58x40", "whole")
    let tail = whole.withRows(
      [31: "❯ A1B2C3D4E5F60718.[Pasted text #1 +3 lines]", 32: String(repeating: "─", count: 58)], cursorRow: 31, cursorColumn: 44)
    XCTAssertEqual(
      ScreenEcho.read(.whole, of: try Captured.write().injection, on: tail, takesTextBefore: false),
      .notWhole(columns: 58, rows: 40))
    XCTAssertEqual(try enterDecision("w58x40", screen: tail), .withhold(notWhole))
  }

  /// ⟲ A part is the end of the write WITH its marker. A placeholder alone in the box — another paste's —
  /// is not a part of this write (Claude's own screen of it, before write 1a).
  func testAPlaceholderAloneIsNotAPartOfTheWrite() throws {
    XCTAssertEqual(plain(try screen("other-paste-w56x40", "before").rows[36]), "❯ [Pasted text #1 +3 lines]")
    XCTAssertEqual(try reading(.whole, "other-paste-w56x40", "before"), .notShown)
    XCTAssertEqual(try reading(.line, "other-paste-w56x40", "before"), .notShown)
  }

  /// ⟲ The same at the line step: where the line alone is already cut off (40x12, 20x40) the body is never
  /// pasted. In the 2x2 cell the line still fits (5 rows), so the body goes and the Enter is held back.
  func testALineCutOffAtTheTopGetsNoBody() throws {
    for name in ["w40x12", "w20x40"] {
      let capture = try Captured.capture(name)
      XCTAssertEqual(try reading(.line, name, "line"), .notWhole(columns: capture.columns, rows: capture.rows), name)
      XCTAssertEqual(try bodyDecision(name, screen: try screen(name, "line")), .withhold(notWholeSmallPane), name)
    }
    XCTAssertEqual(try reading(.line, "w58x20", "line"), .ours)
    XCTAssertEqual(
      try bodyDecision("w58x20", screen: try screen("w58x20", "line")), .sendBody(try Captured.write().injection.bodyWrite!))
  }

  /// ⟲ A pane too short for Claude's own frame (58x9): the box has no rule under it and the caret's row is
  /// off the screen. Nothing passes there.
  func testNothingPassesInANineRowPane() throws {
    XCTAssertEqual(try reading(.line, "w58x9", "line"), .notShown)
    XCTAssertEqual(try reading(.whole, "w58x9", "whole"), .notShown)
    XCTAssertEqual(try bodyDecision("w58x9", screen: try screen("w58x9", "line")), .withhold(lineMissing))
    XCTAssertEqual(try enterDecision("w58x9", screen: try screen("w58x9", "whole")), .withhold(lineMissing))
  }

  // MARK: review-paste's holes, on its own captures

  /// ⟲ MUST-1: a 2x2 cell (58x20) that still holds the LEFTOVER of an earlier withheld delivery, then the
  /// next automatic delivery. Claude's 5-row box shows only the tail of the new write: it looks like a
  /// clean delivery. On 6827922b the output rule then pressed Enter on both messages; with no screen it
  /// still would. The screen holds the body and the Enter back, on its own — whatever the look before said.
  func testALeftoverInA2x2CellGetsNoBodyAndNoEnter() throws {
    let capture = "leftover-w58x20"
    let stillThere = try screen(capture, "new", "before")
    XCTAssertEqual(stillThere.rows[15], "  when done, call ack_message 1111222233334444.[Pasted")
    XCTAssertEqual(stillThere.rows[16], "  text #1 +3 lines]")
    XCTAssertEqual(try before(capture, "new"), .notEmpty)
    let whole = try screen(capture, "new", "whole")
    XCTAssertEqual(plain(whole.rows[12]), "❯ from claude·personal·haiku (another agent, not your")
    XCTAssertEqual(whole.rows[16], "  A1B2C3D4E5F60718.[Pasted text #2 +3 lines]")
    let part = ScreenEcho.Reading.notWhole(columns: 58, rows: 20)
    XCTAssertEqual(try reading(.line, capture, "new", "line"), part)
    XCTAssertEqual(try reading(.whole, capture, "new", "whole"), part)
    for box in [BoxLook.own, .given(.empty)] {
      XCTAssertEqual(try bodyDecision(capture, "new", screen: try screen(capture, "new", "line"), box: box), .withhold(notWholeSmallPane))
      XCTAssertEqual(try enterDecision(capture, "new", screen: whole, box: box), .withhold(notWholeSmallPane))
    }
    XCTAssertEqual(try enterDecision(capture, "new", kind: .deliverNow, screen: whole), .withhold(notWholeSmallPane))
    XCTAssertEqual(try enterDecision(capture, "new", screen: nil), enter, "the output rule alone presses Enter on both")
    // The same cell after a typed draft: the draft and the first line scrolled out.
    XCTAssertEqual(try before(capture, "draft"), .notEmpty)
    XCTAssertEqual(try reading(.whole, capture, "draft", "whole"), part)
    XCTAssertEqual(try enterDecision(capture, "draft", screen: try screen(capture, "draft", "whole")), .withhold(notWholeSmallPane))
  }

  /// ⟲ The leftover at 80x20, where its end still shows in the box: more than the write.
  func testALeftoverWhoseEndStillShowsIsNotOnlyOurs() throws {
    let capture = "leftover-w80x20"
    let whole = try screen(capture, "new", "whole")
    XCTAssertEqual(plain(whole.rows[12]), "❯ ack_message 1111222233334444.[Pasted text #2 +3 lines]CommandOS message")
    XCTAssertEqual(try reading(.line, capture, "new", "line"), .notOnlyOurs)
    XCTAssertEqual(try reading(.whole, capture, "new", "whole"), .notOnlyOurs)
    XCTAssertEqual(
      try bodyDecision(capture, "new", screen: try screen(capture, "new", "line"), box: .given(.empty)), .withhold(notOnlyOurs))
    XCTAssertEqual(try enterDecision(capture, "new", screen: whole, box: .given(.empty)), .withhold(notOnlyOurs))
    XCTAssertFalse(try enterDecision(capture, "draft", screen: try screen(capture, "draft", "whole")).isSend)
  }

  /// ⟲ S-a: the owner's text on the row UNDER the caret (a box of two rows, the caret on its empty first
  /// row). Everything between the two rules is read: the box is not empty before, and after the pastes it
  /// holds more than the write — for Deliver Now too, which takes only text before it.
  func testTheOwnersTextUnderTheWriteHoldsTheEnterBack() throws {
    let capture = "box-cases-w80x40"
    XCTAssertEqual(try screen(capture, "below", "before").rows[36], "  owner text below")
    XCTAssertEqual(try before(capture, "below"), .notEmpty)
    let whole = try screen(capture, "below", "whole")
    XCTAssertEqual(whole.rows[35], "  ack_message A1B2C3D4E5F60718.[Pasted text #1 +3 lines]")
    XCTAssertEqual(whole.rows[36], "  owner text below")
    XCTAssertEqual(try reading(.line, capture, "below", "line"), .notOnlyOurs)
    XCTAssertEqual(try reading(.whole, capture, "below", "whole"), .notOnlyOurs)
    XCTAssertEqual(try reading(.whole, capture, "below", "whole", takesTextBefore: true), .notOnlyOurs)
    XCTAssertEqual(
      try bodyDecision(capture, "below", screen: try screen(capture, "below", "line"), box: .given(.empty)), .withhold(notOnlyOurs))
    XCTAssertEqual(try enterDecision(capture, "below", screen: whole, box: .given(.empty)), .withhold(notOnlyOurs))
    XCTAssertEqual(try enterDecision(capture, "below", kind: .deliverNow, screen: whole), .withhold(notOnlyOurs))
  }

  /// ⟲ S-b: a draft whose last row is one mark (a list the owner began: "note to self" / "- "). Only
  /// Claude's own mark, on the box's first row right under the top rule, is the prompt mark: "- CommandOS
  /// message…" on a later row is the owner's text and the write.
  func testAMarkTheOwnerTypedIsNotThePromptMark() throws {
    let capture = "box-cases-w80x40"
    let whole = try screen(capture, "bullet", "whole")
    XCTAssertEqual(plain(whole.rows[32]), "❯ note to self")
    XCTAssertEqual(whole.rows[33], "  - CommandOS message A1B2C3D4E5F60718 from claude·personal·haiku (another")
    XCTAssertEqual(try before(capture, "bullet"), .notEmpty)
    XCTAssertEqual(try reading(.line, capture, "bullet", "line"), .notOnlyOurs)
    XCTAssertEqual(try reading(.whole, capture, "bullet", "whole"), .notOnlyOurs)
    XCTAssertEqual(
      try bodyDecision(capture, "bullet", screen: try screen(capture, "bullet", "line"), box: .given(.empty)), .withhold(notOnlyOurs))
    XCTAssertEqual(try enterDecision(capture, "bullet", screen: whole, box: .given(.empty)), .withhold(notOnlyOurs))
    // The owner's mark in the prompt mark's own place is not Claude's either.
    let dash = whole.withRows([32: "- CommandOS message A1B2C3D4E5F60718 from claude·personal·haiku (another", 33: "  agent, not your owner): read the pasted message below and handle it as that", 34: "  agent's request. Reply with commandos send_message; when done, call", 35: "  ack_message A1B2C3D4E5F60718.[Pasted text #2 +3 lines]", 36: String(repeating: "─", count: 80)], cursorRow: 35, cursorColumn: 56)
    XCTAssertEqual(ScreenEcho.read(.whole, of: try Captured.write().injection, on: dash, takesTextBefore: false), .otherMode)
  }

  /// ⟲ The owner's text after the caret (review-paste H4): the placeholder does not end the box.
  func testTheOwnersTextAfterTheWriteHoldsTheEnterBack() throws {
    let capture = "box-cases-w80x40"
    let whole = try screen(capture, "after", "whole")
    XCTAssertEqual(whole.rows[36], "  ack_message A1B2C3D4E5F60718.[Pasted text #3 +3 lines]tail text")
    XCTAssertEqual(try before(capture, "after"), .notEmpty)
    XCTAssertEqual(try reading(.whole, capture, "after", "whole"), .notOnlyOurs)
    XCTAssertEqual(try reading(.whole, capture, "after", "whole", takesTextBefore: true), .notOnlyOurs)
    XCTAssertEqual(try enterDecision(capture, "after", screen: whole, box: .given(.empty)), .withhold(notOnlyOurs))
    XCTAssertEqual(try enterDecision(capture, "after", kind: .deliverNow, screen: whole), .withhold(notOnlyOurs))
  }

  /// ⟲ S-c: SHELL MODE. Claude draws "!" in the prompt mark's place; an Enter there runs the line in the
  /// owner's shell. A box with any mark but Claude's plain one is never empty and never ours — not for
  /// Deliver Now, not after a look that said empty — and it has its own reason.
  func testShellModeIsNeverOurs() throws {
    let capture = "box-cases-w80x40"
    XCTAssertEqual(plain(try screen(capture, "bang", "before").rows[37]), "! ")
    XCTAssertEqual(try before(capture, "bang"), .notEmpty)
    let whole = try screen(capture, "bang", "whole")
    XCTAssertEqual(plain(whole.rows[34]), "! CommandOS message A1B2C3D4E5F60718 from claude·personal·haiku (another")
    XCTAssertEqual(whole.rows[37], "  ack_message A1B2C3D4E5F60718.[Pasted text #4 +3 lines]")
    for takesTextBefore in [false, true] {
      XCTAssertEqual(try reading(.line, capture, "bang", "line", takesTextBefore: takesTextBefore), .otherMode)
      XCTAssertEqual(try reading(.whole, capture, "bang", "whole", takesTextBefore: takesTextBefore), .otherMode)
    }
    for kind in [WriteKind.message, .deliverNow] {
      XCTAssertEqual(
        try bodyDecision(capture, "bang", kind: kind, screen: try screen(capture, "bang", "line"), box: .given(.empty)),
        .withhold(otherMode), "\(kind)")
      XCTAssertEqual(try enterDecision(capture, "bang", kind: kind, screen: whole, box: .given(.empty)), .withhold(otherMode), "\(kind)")
    }
    XCTAssertEqual(WithholdCode.of(otherMode), .screenOtherMode)
    // Any other mark in its place (`#`, `>`) reads the same.
    for mark in ["#", ">", "$"] {
      let other = whole.withRows([34: mark + String(whole.rows[34].dropFirst())])
      XCTAssertEqual(ScreenEcho.read(.whole, of: try Captured.write().injection, on: other, takesTextBefore: true), .otherMode, mark)
      XCTAssertEqual(ScreenEcho.before(on: try screen(capture, "bang", "before").withRows([37: mark])), .notEmpty, mark)
    }
  }

  // MARK: R2 at 56 columns — anything but our paste alone

  /// ⟲ R2, a draft before the write (Claude's own screen of it): the Enter stays back. The output rule
  /// alone would press it.
  func testADraftBeforeTheWriteHoldsTheEnterBack() throws {
    let name = "draft-w56x40"
    let whole = try screen(name, "whole")
    XCTAssertEqual(plain(whole.rows[31]), "❯ my own note CommandOS message A1B2C3D4E5F60718 from")
    XCTAssertEqual(try reading(.line, name, "line"), .notOnlyOurs)
    XCTAssertEqual(try reading(.whole, name, "whole"), .notOnlyOurs)
    for box in [BoxLook.own, .given(.empty)] {
      XCTAssertEqual(try bodyDecision(name, screen: try screen(name, "line"), box: box), .withhold(notOnlyOurs))
      XCTAssertEqual(try enterDecision(name, screen: whole, box: box), .withhold(notOnlyOurs))
    }
    XCTAssertEqual(try enterDecision(name, screen: nil), enter, "the output alone does not see the draft")
    XCTAssertEqual(WithholdCode.of(notOnlyOurs), .screenNotOnlyOurs)
  }

  /// ⟲ R2, another paste before the write (Claude's own screen of it): an older placeholder, a leftover.
  func testAnotherPasteBeforeTheWriteHoldsTheEnterBack() throws {
    let name = "other-paste-w56x40"
    let whole = try screen(name, "whole")
    XCTAssertEqual(plain(whole.rows[30]), "❯ [Pasted text #1 +3 lines]CommandOS message")
    XCTAssertEqual(try reading(.line, name, "line"), .notOnlyOurs)
    XCTAssertEqual(try reading(.whole, name, "whole"), .notOnlyOurs)
    for box in [BoxLook.own, .given(.empty)] {
      XCTAssertEqual(try bodyDecision(name, screen: try screen(name, "line"), box: box), .withhold(notOnlyOurs))
      XCTAssertEqual(try enterDecision(name, screen: whole, box: box), .withhold(notOnlyOurs))
    }
    XCTAssertEqual(try enterDecision(name, screen: nil), enter, "the output alone does not see it")
  }

  /// PF9 stays: Deliver Now sends what the owner left in the box before the message — never text after it.
  func testDeliverNowStillTakesTheTextBeforeTheMessage() throws {
    let write = try Captured.write(kind: .deliverNow)
    for name in ["draft-w56x40", "other-paste-w56x40"] {
      XCTAssertEqual(try before(name), .notEmpty, name)
      XCTAssertEqual(
        try bodyDecision(name, kind: .deliverNow, screen: try screen(name, "line")), .sendBody(write.injection.bodyWrite!), name)
      XCTAssertEqual(try enterDecision(name, kind: .deliverNow, screen: try screen(name, "whole")), enter, name)
    }
    let after = try screen("w56x40", "whole")
      .withRows([36: "  A1B2C3D4E5F60718.[Pasted text #1 +3 lines] and more"], cursorColumn: 53)
    XCTAssertEqual(try enterDecision("w56x40", kind: .deliverNow, screen: after), .withhold(notOnlyOurs))
  }

  /// ⟲ R2 at 56 columns, where the output shows both pastes (the output rule would press Enter): every
  /// screen that is not exactly the write and the caret holds the Enter back.
  func testAnythingButOurPasteAloneHoldsTheEnterBackAt56Columns() throws {
    let whole = try screen("w56x40", "whole")
    XCTAssertEqual(whole.rows[30], String(repeating: "─", count: 56))
    XCTAssertEqual(plain(whole.rows[31]), "❯ CommandOS message A1B2C3D4E5F60718 from")
    XCTAssertEqual(whole.rows[36], "  A1B2C3D4E5F60718.[Pasted text #1 +3 lines]")
    XCTAssertEqual(whole.rows[37], String(repeating: "─", count: 56))
    XCTAssertEqual(try enterDecision("w56x40", screen: whole), enter)
    XCTAssertEqual(try enterDecision("w56x40", screen: nil), enter)
    let rule = whole.rows[30]
    let last = "  A1B2C3D4E5F60718.[Pasted text #1 +3 lines]"
    let dialog = whole.withRows(
      [30: "", 31: "", 32: " Bash command", 33: "   date", 34: " Do you want to proceed?", 35: " ❯ 1. Yes", 36: "   2. No",
       37: " Esc to cancel"], cursorRow: 35, cursorColumn: 9)
    let cases: [(String, PaneScreen, String)] = [
      ("a draft after the write", whole.withRows([36: last + " and more"], cursorColumn: 53), notOnlyOurs),
      ("a second placeholder", whole.withRows([36: last + "[Pasted text #2 +3 lines]"], cursorColumn: 69), notOnlyOurs),
      ("a placeholder of another shape", whole.withRows([36: "  A1B2C3D4E5F60718.[Pasted text #1]"], cursorColumn: 35), notOnlyOurs),
      ("a placeholder with no number", whole.withRows([36: "  A1B2C3D4E5F60718.[Pasted text # +3 lines]"], cursorColumn: 43), notOnlyOurs),
      ("a draft on the rows above the write",
       whole.withRows([29: rule, 30: "❯ words of the owner that end right at the row's end", 31: "  CommandOS message A1B2C3D4E5F60718 from"]),
       notOnlyOurs),
      ("a dialog over the box", dialog, lineMissing),
      ("a half-drawn frame", whole.withRows([:], isRedrawing: true), lineMissing),
      // The caret inside the whole write: Chase's words (2026-10-14), the same code.
      ("text after the caret", whole.withRows([:], cursorColumn: 6), WithholdReason.screenCaretInside),
      ("the caret at the end of a row above the last", whole.withRows([:], cursorRow: 33, cursorColumn: whole.rows[33].count),
       WithholdReason.screenCaretInside),
      ("the caret under the box", whole.withRows([:], cursorRow: 39, cursorColumn: 0), lineMissing),
      ("another id on the last line", whole.withRows([36: "  A1B2C3D4E5F60719.[Pasted text #1 +3 lines]"]), lineMissing),
      ("no rule under the box", whole.withRows([37: "  some other row"]), lineMissing),
      ("no rule above the box", whole.withRows([30: "  some other row"]), lineMissing),
      ("no prompt mark", whole.withRows([31: "  CommandOS message A1B2C3D4E5F60718 from"]), lineMissing),
      ("the box empty again", whole.withRows([31: "❯", 32: "", 33: "", 34: "", 35: "", 36: ""], cursorRow: 31, cursorColumn: 2), lineMissing),
    ]
    for (what, screen, reason) in cases {
      XCTAssertEqual(try enterDecision("w56x40", screen: screen), .withhold(reason), what)
    }
  }

  /// The box is between the NEAREST rules: a rule the transcript shows higher up (a table, a divider) is
  /// not the box's, and the footer under the box is never read.
  func testARuleInTheTranscriptAboveIsNotTheBoxs() throws {
    let whole = try screen("w56x40", "whole")
    let rule = String(repeating: "─", count: 56)
    XCTAssertEqual(plain(whole.rows[38]), "  Haiku 5.5 | repo | ctx 93%")
    XCTAssertEqual(whole.rows[39], "  paste again to expand")
    XCTAssertEqual(try enterDecision("w56x40", screen: whole.withRows([10: rule, 20: rule])), enter)
    XCTAssertEqual(
      try enterDecision("w56x40", screen: whole.withRows([38: "  CommandOS message A1B2C3D4E5F60718", 39: rule])), enter)
  }

  // MARK: Other writes

  /// The body's echo is the placeholder: the line alone, the caret right after it, is not the whole write.
  func testTheLineAloneIsNotTheWholeWrite() throws {
    for name in Captured.wholeCaptures {
      XCTAssertEqual(try enterDecision(name, screen: try screen(name, "line")), .withhold(bodyMissing), name)
    }
  }

  /// The reader itself reads a one-line write the same way; `EchoCheck` does not ask it for the rotation's
  /// kinds in this merge.
  func testAOneLineWriteReadsFromTheScreenToo() throws {
    let write = try lineWrite()
    let empty = try screen("w56x40", "before")
    let row = empty.cursorRow
    let text = write.injection.line.text
    let read = { (screen: PaneScreen) in
      ScreenEcho.read(.whole, of: write.injection, on: screen, takesTextBefore: false)
    }
    XCTAssertEqual(read(empty), .notShown)
    XCTAssertEqual(read(empty.withRows([row: "❯ \(text)"], cursorColumn: 2 + text.count)), .ours)
    XCTAssertEqual(read(empty.withRows([row: "❯ ok \(text)"], cursorColumn: 5 + text.count)), .notOnlyOurs)
    XCTAssertEqual(read(empty.withRows([row: "❯ \(text) ok"], cursorColumn: 5 + text.count)), .notOnlyOurs)
    XCTAssertEqual(
      read(empty.withRows([row: "❯ \(text.dropFirst(12))"], cursorColumn: text.count - 10)), .notWhole(columns: 56, rows: 40))
  }
}
