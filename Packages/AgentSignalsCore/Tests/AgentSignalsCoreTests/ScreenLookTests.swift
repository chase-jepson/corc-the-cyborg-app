import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// lane-prec (blocker 4): the screen rule's catch-all (`Reading.notShown`) names which check spoke
/// (`ScreenEcho.Unseen`), and a write the screen rule held carries a record of its last look (`ScreenLook`)
/// — counts, flags, enums and geometry, never text. The outward code and sentence stay
/// `screenLineMissing` for every sub-reason, and nothing here lets an Enter through.
///
/// The screens are the QA pane's own (`w58x40-*`, 58x40): the box's top rule on row 30, its six rows 31–36
/// (the line, then `[Pasted text #1 +3 lines]`), its bottom rule on row 37, the caret after `]` at (36, 19).
final class ScreenLookTests: XCTestCase {
  private func screen(_ moment: String) throws -> PaneScreen {
    try ClaudePasteEchoFixture.screen("w58x40-\(moment)")
  }

  private func look(_ screen: PaneScreen) throws -> ScreenEcho.Look {
    ScreenEcho.look(.whole, of: try ClaudePasteEchoFixture.write().injection, on: screen, takesTextBefore: false)
  }

  /// The guard's own reason on `screen`, the box seen empty before the write.
  private func reason(_ screen: PaneScreen) throws -> String? {
    EchoCheck.problem(
      .whole, of: try ClaudePasteEchoFixture.write().injection, kind: .message, provider: .claude,
      since: TerminalModeTracker().mark, terminal: TerminalModeTracker(), screen: screen, boxBefore: .empty)
  }

  /// The whole write as captured: ours, and the rows the tests below change are where they say.
  func testTheCapturedWholeWriteIsOurs() throws {
    let whole = try screen("whole")
    XCTAssertEqual(try look(whole), .shown(.ours))
    XCTAssertEqual(whole.cursorRow, 36)
    XCTAssertEqual(whole.cursorColumn, 19)
    XCTAssertTrue(whole.rows[30].hasPrefix("────────"))
    XCTAssertTrue(whole.rows[31].hasPrefix("❯"))
    XCTAssertTrue(whole.rows[31].contains("CommandOS message"))
    XCTAssertTrue(whole.rows[37].hasPrefix("────────"))
  }

  /// ⟲ A frame half drawn (synchronized output on): `redrawing`.
  func testAHalfDrawnFrameIsUnseenAsRedrawing() throws {
    XCTAssertEqual(try look(try screen("whole").changing(isRedrawing: true)), .unseen(.redrawing))
  }

  /// ⟲ The cursor outside the box — parked in the transcript, on the bottom rule, off the screen: `noBox`.
  func testACursorOutsideTheBoxIsUnseenAsNoBox() throws {
    let whole = try screen("whole")
    for (row, column) in [(4, 0), (37, 0), (40, 0), (-1, 0)] {
      XCTAssertEqual(try look(whole.changing(cursorRow: row, cursorColumn: column)), .unseen(.noBox), "\(row)")
    }
  }

  /// ⟲ A letter where the prompt mark stands: `markIsText`.
  func testALetterInTheMarksPlaceIsUnseenAsMarkIsText() throws {
    let whole = try screen("whole")
    let lettered = whole.changing(rows: [31: "A" + whole.rows[31].dropFirst()])
    XCTAssertEqual(try look(lettered), .unseen(.markIsText))
  }

  /// ⟲ C, the click-inside lookalike: the box holds exactly the write and the caret stands inside it — on
  /// the box's first row, or earlier on its last row: `caretInsideText`.
  func testACaretInsideTheTextIsUnseenAsCaretInsideText() throws {
    let whole = try screen("whole")
    XCTAssertEqual(try look(whole.changing(cursorRow: 31, cursorColumn: 10)), .unseen(.caretInsideText))
    XCTAssertEqual(try look(whole.changing(cursorColumn: 12)), .unseen(.caretInsideText))
  }

  /// ⟲ Review LOW-3: the caret past the end of the box's last row — what a wide character or a trailing blank
  /// on that row reads as (the column counts cells, the row's length characters): `caretPastText`.
  func testACaretPastTheTextIsUnseenAsCaretPastText() throws {
    let whole = try screen("whole")
    XCTAssertEqual(try look(whole.changing(cursorColumn: 20)), .unseen(.caretPastText))
    XCTAssertEqual(try look(whole.changing(cursorColumn: 40)), .unseen(.caretPastText))
  }

  /// ⟲ Other text in the box: `otherText`.
  func testOtherTextInTheBoxIsUnseenAsOtherText() throws {
    XCTAssertEqual(try look(try screen("whole").changing(rows: [31: "❯ something else"])), .unseen(.otherText))
  }

  /// ⟲ Every sub-reason still reads `notShown` and holds the Enter with the code `screenLineMissing`. Only
  /// the caret inside the whole write has its own words — Chase's ruling (2026-10-14), word for word; every
  /// other sub-reason keeps the line's.
  func testEverySubReasonKeepsTheOutwardCodeAndOnlyTheCaretInsideHasItsOwnWords() throws {
    let whole = try screen("whole")
    let variants: [(ScreenEcho.Unseen, PaneScreen)] = [
      (.redrawing, whole.changing(isRedrawing: true)), (.noBox, whole.changing(cursorRow: 4, cursorColumn: 0)),
      (.markIsText, whole.changing(rows: [31: "A" + whole.rows[31].dropFirst()])),
      (.caretInsideText, whole.changing(cursorRow: 31, cursorColumn: 10)),
      (.caretPastText, whole.changing(cursorColumn: 20)),
      (.otherText, whole.changing(rows: [31: "❯ something else"])),
    ]
    XCTAssertEqual(Set(variants.map(\.0)), Set(ScreenEcho.Unseen.allCases))
    let ruling = "The message is in this session's input box, but the cursor is not at its end. Corc did not press Enter."
    XCTAssertEqual(WithholdReason.screenCaretInside, ruling)
    for (unseen, variant) in variants {
      XCTAssertEqual(ScreenEcho.read(.whole, of: try ClaudePasteEchoFixture.write().injection, on: variant, takesTextBefore: false), .notShown)
      let held = try XCTUnwrap(try reason(variant), "\(unseen)")
      XCTAssertEqual(held, unseen == .caretInsideText ? ruling : "The pasted line did not show on this session's screen.", "\(unseen)")
      XCTAssertEqual(WithholdCode.of(held), .screenLineMissing, "\(unseen)")
    }
  }

  /// ⟲ The recorder, end to end: the click-inside lookalike after both pastes. The Enter is held after the
  /// whole wait (code `screenLineMissing`, Chase's words for the caret inside), and the outcome carries every
  /// field of the last look the guard decided on, the line's wait, and the give-up's own look.
  func testAHeldPasteRecordsWhatItsLastLookShowed() async throws {
    let clicked = try screen("whole").changing(cursorRow: 31, cursorColumn: 10)
    let pane = try await ScreenedFakePane.ready(
      screens: [try screen("before"), try screen("line"), clicked], wholeAfterTheBody: 0, fedBefore: 5_000,
      fedPerWrite: 300)
    let outcome = await pane.run(try ClaudePasteEchoFixture.write())
    guard case .uncertain(let reason, enterSent: false, let recorded) = outcome, let look = recorded else {
      return XCTFail("\(outcome)")
    }
    XCTAssertEqual(reason, WithholdReason.screenCaretInside)
    XCTAssertEqual(WithholdCode.of(reason), .screenLineMissing)
    let writes = await pane.inner.writes
    XCTAssertEqual(writes.count, 2, "no Enter")
    XCTAssertEqual(look.part, .whole)
    XCTAssertEqual(look.seen, .unseen(.caretInsideText))
    XCTAssertEqual(look.before, .empty)
    XCTAssertEqual([look.cursorRow, look.cursorColumn, look.screenRows], [31, 10, 40])
    XCTAssertEqual([look.isCursorVisible, look.isAlternateScreen, look.isRedrawing], [true, true, false])
    XCTAssertEqual(
      look.box,
      ScreenEcho.BoxFacts(
        topRuleRow: 30, bottomRuleRow: 37, rowCount: 6, caretRowLength: clicked.rows[31].count, isLine: false,
        hasLine: true, hasMarker: true, endsInPlaceholder: true, screenHasLine: true))
    let view = try XCTUnwrap(look.view)
    XCTAssertEqual([view.columns, view.rows, view.ptyColumns, view.ptyRows], [58, 40, 58, 40])
    XCTAssertEqual([view.topVisibleRow, view.bufferBase], [0, 0])
    XCTAssertEqual(view.fedBytes, 5_600)
    XCTAssertGreaterThanOrEqual(try XCTUnwrap(view.secondsSinceFed), PaneInjectionRunner.echoTimeout)
    XCTAssertEqual(look.viewBytesSinceWrite, 600)
    // The splitter, both sides at the same look: two frames read and two taken since write 1a, none in
    // flight — the view held all it was handed: not a late feed.
    XCTAssertEqual(look.framesReadSinceWrite, 2)
    XCTAssertEqual(look.framesFedSinceWrite, 2)
    XCTAssertEqual(view.feed.framesInFlight, 0)
    XCTAssertNil(view.feed.secondsOldestInFlight)
    XCTAssertEqual(view.focus, .init(isFirstResponder: true, isWindowKey: true, isAppActive: true, isFocusReporting: true))
    // LOW-4: the line's wait before write 1b — one look, the line ours at once.
    XCTAssertEqual(look.lineWait?.looks, 1)
    XCTAssertEqual(look.lineWait?.readings, ["ours": 1])
    XCTAssertEqual(look.lineWait?.msToLineOnScreen, 10)
    // SHOULD-2: the give-up's own drain, right after the hold, read the same.
    XCTAssertEqual(
      look.afterHold,
      ScreenLook.AfterHold(seen: .unseen(.caretInsideText), framesInFlight: 0, msOldestFrameInFlight: nil, msAfterLastLook: 0))
    XCTAssertGreaterThanOrEqual(look.looks, Int(PaneInjectionRunner.echoTimeout / PaneInjectionRunner.pollInterval))
    // Every look of the Enter wait saw the whole write with the caret inside it, and the line from that
    // wait's first look on: right after the Enter delay that follows write 1b.
    XCTAssertEqual(look.readings, ["caretInsideText": look.looks])
    let lineShownAt = try XCTUnwrap(look.msToLineOnScreen)
    XCTAssertGreaterThanOrEqual(lineShownAt, Int(PromptInjection.enterDelay * 1000))
    XCTAssertLessThanOrEqual(lineShownAt, Int(PromptInjection.enterDelay * 1000) + 50)
    let waited = (PromptInjection.enterDelay + PaneInjectionRunner.echoTimeout) * 1000
    XCTAssertGreaterThanOrEqual(look.msSinceWrite, Int(waited))
    XCTAssertGreaterThan(try XCTUnwrap(look.outputTextBytesSinceWrite), 0)
    XCTAssertEqual(look.outputReadsSinceWrite, 2)
    XCTAssertNotNil(look.msSinceOutput)

    let facts = look.facts
    XCTAssertEqual(
      Set(facts.numbers.keys),
      [
        "cursorRow", "cursorColumn", "screenRows", "looks", "msSinceWrite", "outputTextBytesSinceWrite",
        "outputReadsSinceWrite", "msSinceOutput", "topRuleRow", "bottomRuleRow", "boxRows", "caretRowLength",
        "viewBytesSinceWrite", "viewColumns", "viewRows", "ptyColumns", "ptyRows", "yDisp", "yBase", "msSinceViewFed",
        "msToLineOnScreen", "seenCaretInsideText", "framesReadSinceWrite", "framesFedSinceWrite", "framesInFlight",
        "lineWaitLooks", "lineWaitMsToLineOnScreen", "lineWaitSeenOurs", "afterHoldMsAfterLastLook",
        "afterHoldFramesInFlight",
      ])
    XCTAssertEqual(
      Set(facts.flags.keys),
      [
        "isCursorVisible", "isAlternateScreen", "isRedrawing", "boxIsLine", "boxHasLine", "boxHasMarker",
        "boxEndsInPlaceholder", "screenHasLine", "viewIsFirstResponder", "viewWindowIsKey", "appIsActive",
        "focusReporting",
      ])
    XCTAssertEqual(
      facts.words,
      [
        "part": "whole", "reading": "notShown", "unseen": "caretInsideText", "before": "empty",
        "afterHoldReading": "notShown", "afterHoldUnseen": "caretInsideText",
      ])
  }

  /// ⟲ The record holds no text: every word is an enum's name, whatever the screen and the message say.
  func testTheRecordsWordsAreOnlyNames() async throws {
    let names = Set(["line", "whole", "none", "empty", "notEmpty", "notSeen"])
      .union(["ours", "lineOnly", "notOnlyOurs", "notWhole", "otherMode", "notAlternate", "notShown"])
      .union(ScreenEcho.Unseen.allCases.map(\.rawValue))
    let whole = try screen("whole")
    for shown in [whole.changing(rows: [31: "❯ something else"]), whole.changing(cursorRow: 4, cursorColumn: 0)] {
      let pane = try await ScreenedFakePane.ready(
        screens: [try screen("before"), try screen("line"), shown], wholeAfterTheBody: 0)
      guard case .uncertain(_, _, let recorded) = await pane.run(try ClaudePasteEchoFixture.write()), let look = recorded else {
        return XCTFail("not held")
      }
      XCTAssertTrue(Set(look.facts.words.values).isSubset(of: names), "\(look.facts.words)")
      XCTAssertNil(look.view, "no view facts given")
      XCTAssertNil(look.viewBytesSinceWrite)
    }
  }

  /// ⟲ Review SHOULD-1: a late LAST frame that draws nothing visible (a cursor move, the end of synchronized
  /// output) moves neither the bytes nor the monitor's visible counts, yet the splitter sees it: frames
  /// handed to the view and not taken, at the last look and at the give-up's, with the oldest one's age.
  func testAFrameInFlightAtTheLastLookIsRecordedAsALateFeed() async throws {
    let clicked = try screen("whole").changing(cursorRow: 31, cursorColumn: 10)
    let pane = try await ScreenedFakePane.ready(
      screens: [try screen("before"), try screen("line"), clicked], wholeAfterTheBody: 0, fedBefore: 5_000,
      fedPerWrite: 300, inFlightAfterTheBody: 1)
    guard case .uncertain(_, enterSent: false, let recorded) = await pane.run(try ClaudePasteEchoFixture.write()),
      let look = recorded
    else { return XCTFail("not held") }
    let view = try XCTUnwrap(look.view)
    XCTAssertEqual(view.feed.framesInFlight, 1)
    XCTAssertGreaterThanOrEqual(try XCTUnwrap(view.feed.secondsOldestInFlight), PaneInjectionRunner.echoTimeout)
    XCTAssertEqual(look.framesReadSinceWrite, 3)
    XCTAssertEqual(look.framesFedSinceWrite, 2)
    XCTAssertEqual(look.afterHold?.framesInFlight, 1)
    XCTAssertEqual(look.facts.numbers["framesInFlight"], 1)
    XCTAssertGreaterThanOrEqual(try XCTUnwrap(look.facts.numbers["msOldestFrameInFlight"]), 3000)
    XCTAssertEqual(look.facts.numbers["afterHoldFramesInFlight"], 1)
  }

  /// ⟲ Review LOW-5: the monitor's counts since write 1a count forward only, like the view's.
  func testTheOutputCountsSinceTheWriteNeverWrap() async throws {
    let inner = try FakeAgentPane()
    try await inner.start()
    let state = await inner.drain()
    let terminal = state.signals.terminal
    let ahead = TerminalModeTracker.Mark(count: terminal.visibleOutputCount + 5, textCount: terminal.visibleTextCount + 9)
    let look = try XCTUnwrap(
      ScreenLook.of(
        .whole, of: try ClaudePasteEchoFixture.write(),
        state: InjectionPaneState(now: state.now, signals: state.signals, context: state.context, screen: try screen("whole")),
        wait: WaitTally(), startedAt: state.now, mark: ahead, before: nil, boxBefore: .empty))
    XCTAssertNil(look.outputTextBytesSinceWrite)
    XCTAssertNil(look.outputReadsSinceWrite)
    XCTAssertNil(look.facts.numbers["outputTextBytesSinceWrite"])
    let behind = try XCTUnwrap(
      ScreenLook.of(
        .whole, of: try ClaudePasteEchoFixture.write(),
        state: InjectionPaneState(now: state.now, signals: state.signals, context: state.context, screen: try screen("whole")),
        wait: WaitTally(), startedAt: state.now, mark: TerminalModeTracker.Mark(count: 0, textCount: 0), before: nil,
        boxBefore: .empty))
    XCTAssertEqual(behind.outputTextBytesSinceWrite, terminal.visibleTextCount)
  }

  /// ⟲ The bytes fed since write 1a count forward only: a view made again in between (its count started
  /// over) has no count, never a wrapped one.
  func testAViewMadeAgainHasNoByteCount() async throws {
    let inner = try FakeAgentPane()
    try await inner.start()
    let state = await inner.drain()
    let shown = try screen("whole")
    func viewed(fed: UInt64) -> PaneScreen {
      PaneScreen(
        rows: shown.rows, cursorRow: shown.cursorRow, cursorColumn: shown.cursorColumn, isCursorVisible: true,
        isAlternateScreen: true,
        view: ViewFacts(
          columns: 58, rows: 40, ptyColumns: 58, ptyRows: 40, topVisibleRow: 0, bufferBase: 0,
          feed: ViewFeed.Snapshot(
            framesHanded: fed, framesFed: fed, fedBytes: fed, secondsSinceFed: 0.1, secondsOldestInFlight: nil),
          focus: .init(isFirstResponder: false, isWindowKey: false, isAppActive: false, isFocusReporting: false)))
    }
    func look(before: UInt64, now: UInt64) throws -> ScreenLook? {
      ScreenLook.of(
        .whole, of: try ClaudePasteEchoFixture.write(),
        state: InjectionPaneState(now: state.now, signals: state.signals, context: state.context, screen: viewed(fed: now)),
        wait: WaitTally(), startedAt: state.now, mark: state.signals.terminal.mark, before: viewed(fed: before),
        boxBefore: .empty)
    }
    XCTAssertEqual(try look(before: 40, now: 100)?.viewBytesSinceWrite, 60)
    XCTAssertEqual(try look(before: 100, now: 100)?.viewBytesSinceWrite, 0)
    let remade = try XCTUnwrap(try look(before: 9_000, now: 100))
    XCTAssertNil(remade.viewBytesSinceWrite)
    XCTAssertNil(remade.facts.numbers["viewBytesSinceWrite"])
  }

  /// ⟲ The tally counts every look of the wait by what it read: an echo that shows late is seen as late,
  /// whatever the last look read. Here the box holds other text until 1 s into the Enter wait, then the
  /// whole write with the caret inside it.
  func testTheTallyCountsEveryLookOfTheWait() async throws {
    let whole = try screen("whole")
    let other = whole.changing(rows: [31: "❯ something else"])
    var wait = WaitTally()
    let inner = try FakeAgentPane()
    try await inner.start()
    let state = await inner.drain()
    let write = try ClaudePasteEchoFixture.write()
    for index in 0..<10 {
      let shown = index < 4 ? other : whole.changing(cursorRow: 31, cursorColumn: 10)
      wait = wait.adding(
        InjectionPaneState(
          now: state.now.addingTimeInterval(Double(index) * 0.05), signals: state.signals, context: state.context,
          screen: shown),
        .whole, of: write)
    }
    wait = wait.adding(InjectionPaneState(now: state.now, signals: state.signals, context: state.context), .whole, of: write)
    XCTAssertEqual(wait.looks, 11)
    XCTAssertEqual(wait.readings, ["otherText": 4, "caretInsideText": 6, "noScreen": 1])
    XCTAssertEqual(wait.firstLineOnScreenAt, state.now.addingTimeInterval(0.2))
  }

  /// ⟲ Only the screen rule's holds carry a record: a permission prompt during the Enter delay holds the
  /// Enter with no look.
  func testAHoldThatIsNotTheScreensCarriesNoLook() async throws {
    let pane = try await ScreenedFakePane.ready(
      screens: [try screen("before"), try screen("line"), try screen("whole")], wholeAfterTheBody: 0, fedBefore: 0)
    await pane.inner.setAfterWrite { pane, index in
      if index == 1 { await pane.schedule("PermissionRequest", in: 0.2, ["tool_name": "Bash"]) }
    }
    let outcome = await pane.run(try ClaudePasteEchoFixture.write())
    XCTAssertEqual(outcome, .uncertain(InjectionHold.permissionPrompt.text, enterSent: false, look: nil))
  }
}
