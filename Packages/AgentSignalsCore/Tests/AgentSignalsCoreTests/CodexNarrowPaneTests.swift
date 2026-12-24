import Foundation
import XCTest
@testable import AgentSignalsCore

/// #87: a pane too narrow for Codex's status line. After the first turn the thread's title makes the row longer than a half-width pane, Codex cuts it, and the
/// label that names the conversation goes. A cut row reads as main only with proof from elsewhere: real 0.164.0 frames (`codex/gaps-narrow-screens.txt`,
/// docs/evidence/codex-narrow-pane-2026-11-03.md) at 40 to 100 columns, on the main thread, in `/side`, and with a sub-agent.
final class CodexNarrowPaneTests: XCTestCase {
  static let path = "codex/gaps-narrow-screens.txt"
  static let short = "Run sleep command"
  static let long = "Investigate why the checkout flow dr"
  static let widths = [40, 60, 65, 70, 80, 100]

  private func screen(_ name: String, file: StaticString = #filePath, line: UInt = #line) throws -> PaneScreen {
    try CodexScreenFixture.screen(name, in: Self.path, file: file, line: line)
  }

  private func reading(
    _ screen: PaneScreen, had: Bool = false, name: String? = short, own: Bool = false
  ) -> CodexScreenReading {
    CodexScreenReader.read(screen, hasHadSubAgent: had, threadName: name, ownWriteStart: own ? "CommandOS" : nil)
  }

  /// A main screen at `width` with its status row replaced.
  private func row(_ text: String, on base: String = "main-65") throws -> PaneScreen {
    let shown = try screen(base)
    return shown.replacing([shown.rows.count - 2: text])
  }

  // MARK: A Relaunch's words (#87)

  /// ⟲ Corc knows a pane has a conversation once it follows a rollout. Codex writes none before a first turn, so a pane with none hears the words that are true either way.
  func testAThreadHasAConversationOnceItFollowsARollout() {
    XCTAssertFalse(CodexThreadWatch().hasConversation)
    XCTAssertTrue(CodexThreadWatch().following("/private/tmp/r.jsonl").hasConversation)
  }

  // MARK: The main thread

  /// ⟲ The owner's symptom: the main thread reads as main at every width, its row cut or not, with a real title. Its side conversation hidden or closed too.
  func testTheMainThreadReadsAsMainAtEveryWidth() throws {
    let sets = [("main", Self.short), ("main-hidden", Self.short), ("main-closed", Self.short), ("long-main", Self.long)]
    for (prefix, title) in sets {
      for width in Self.widths {
        let shown = try screen("\(prefix)-\(width)")
        XCTAssertEqual(reading(shown, name: title), .mainConversation, "\(prefix)-\(width)")
        XCTAssertTrue(CodexScreenReader.showsIdleMainBox(shown, hasHadSubAgent: false, threadName: title), "\(prefix)-\(width)")
      }
    }
    XCTAssertTrue(try screen("main-65").rows[38].hasSuffix("Run sleep co…"), "the reported row is cut in the name")
    XCTAssertTrue(try screen("main-40").rows[38].hasSuffix("/private/tmp/corc-cx…"), "and in the folder")
    XCTAssertTrue(try screen("main-hidden-80").rows[38].hasSuffix("Main [d…"), "and in main's label")
  }

  /// ⟲ This write's own text in the box: the empty box's words are gone, and the look that typed it stands. Nothing else does.
  func testCorcsOwnWriteInTheBoxReadsAsMain() throws {
    for width in [40, 65, 80] {
      let typed = try screen("long-typed-\(width)")
      XCTAssertEqual(reading(typed, name: Self.long, own: true), .mainConversation, "\(width)")
      XCTAssertEqual(reading(typed, name: Self.long), .cannotTell(.statusLineCut), "\(width), an owner's draft holds")
    }
    for name in ["main-hidden-draft-40", "main-hidden-draft-65"] {
      XCTAssertEqual(reading(try screen(name)), .cannotTell(.statusLineCut), name)
    }
  }

  /// ⟲ The box must start with this write's own first word: a box holding anything else is no proof, whatever went in before. Bytes as `MonitorInjectionPane` keeps them.
  func testTheBoxMustStartWithThisWritesFirstWord() throws {
    let typed = try screen("long-typed-65")
    let read = { (start: String?) in CodexScreenReader.read(typed, hasHadSubAgent: false, threadName: Self.long, ownWriteStart: start) }
    XCTAssertEqual(read("CommandOS"), .mainConversation)
    for other in ["/goal", "continue", "", nil] { XCTAssertEqual(read(other), .cannotTell(.statusLineCut), other ?? "none") }
    let paste = { (text: String) in PromptInjection.pasteStart + Data(text.utf8) + PromptInjection.pasteEnd }
    XCTAssertEqual(MonitorInjectionPane.firstWord(ofPaste: paste("CommandOS message 7F3A91C2 from a")), "CommandOS")
    XCTAssertEqual(MonitorInjectionPane.firstWord(ofPaste: paste("/goal resume")), "/goal")
    XCTAssertEqual(MonitorInjectionPane.firstWord(ofPaste: paste("continue")), "continue")
  }

  // MARK: A capped box (CX8g)

  private static let cappedPath = "codex/cx8g-capped-box-screens.txt"
  private static let nonce = "1a2b3c4d5e6f7a8b"
  /// What a request of this capture's size pasted: its real words, in `RotationRequest`.
  private static var request: String { LegacyWords.request(nonce: nonce) }
  private static let cappedSizes = ["58x19", "40x14"]

  private func capped(_ name: String, file: StaticString = #filePath, line: UInt = #line) throws -> PaneScreen {
    try CodexScreenFixture.screen(name, in: Self.cappedPath, file: file, line: line)
  }

  private func readingCapped(_ screen: PaneScreen, text: String? = request, had: Bool = false, everyV2: Bool = false, start: String? = "CommandOS") -> CodexScreenReading {
    CodexScreenReader.read(screen, hasHadSubAgent: had, threadName: Self.short, ownWriteStart: start, ownWriteText: text, isEverySubAgentV2: everyV2)
  }

  /// ⟲ The live miss, on Codex's real draw: at 58x19 the box's first row is "files and decisions…" with its mark, and the row is cut. Mutant: no rule for a scrolled box. It reads as main, on this write's end.
  func testACappedBoxHoldingThisWritesEndReadsAsMain() throws {
    for size in Self.cappedSizes {
      let typed = try capped("typed-\(size)")
      XCTAssertTrue(typed.rows.contains { $0.hasSuffix("↑") }, "\(size): the box scrolled")
      XCTAssertTrue(typed.rows[typed.rows.count - 2].contains("…"), "\(size): the row is cut")
      XCTAssertEqual(readingCapped(typed), .mainConversation, size)
      XCTAssertEqual(readingCapped(try capped("typed-back-\(size)")), .mainConversation, "\(size): the caret back home")
    }
    XCTAssertTrue(try capped("typed-58x19").rows[8].hasPrefix("› files and decisions, open questions. End the handoff"), "the row the owner's run named")
  }

  /// ⟲ The first word's rule still reads a box that didn't scroll.
  func testABoxThatDidntScrollStillStandsOnTheFirstWord() throws {
    let whole = try capped("typed-58x39")
    XCTAssertEqual(readingCapped(whole, text: nil), .mainConversation)
    XCTAssertEqual(readingCapped(whole, start: nil), .cannotTell(.statusLineCut))
  }

  /// ⟲ Mutant: no match against the text. Rows that aren't this write's end hold, whatever the rows look like: another nonce, an owner's draft, a write that ended before these words, or no text at all.
  func testRowsThatArentThisWritesEndHold() throws {
    for size in Self.cappedSizes {
      let typed = try capped("typed-\(size)")
      XCTAssertEqual(readingCapped(typed, text: LegacyWords.request(nonce: "ffffffffffffffff")), .cannotTell(.statusLineCut), "\(size): another nonce")
      XCTAssertEqual(readingCapped(typed, text: Self.request + " and more"), .cannotTell(.statusLineCut), "\(size): the write goes on past these rows")
      XCTAssertEqual(readingCapped(typed, text: nil), .cannotTell(.statusLineCut), "\(size): no text")
      XCTAssertEqual(readingCapped(typed, start: nil), .cannotTell(.statusLineCut), "\(size): no first byte went in")
      XCTAssertEqual(readingCapped(typed, text: "1a2b3c4d5e6f7a8b"), .cannotTell(.statusLineCut), "\(size): the rows run past the text")
    }
  }

  /// ⟲ Mutant: no least proof. A box that shows only the nonce is this write's end, and that proves too little. Rows that show the request's last line do prove it.
  func testTooLittleOfTheWritesEndHolds() throws {
    let typed = try capped("typed-58x19")
    let prompt = try XCTUnwrap(typed.rows.firstIndex { $0.hasSuffix("↑") })
    let boxOf = { (shown: [String]) -> PaneScreen in
      var rows = typed.rows
      rows[prompt] = "›" + String(repeating: " ", count: 55) + "↑"
      for index in (prompt + 1)...typed.cursorRow { rows[index] = "" }
      for (offset, row) in shown.enumerated() { rows[typed.cursorRow - shown.count + 1 + offset] = "  " + row }
      return PaneScreen(rows: rows, cursorRow: typed.cursorRow, cursorColumn: (shown.last?.count ?? 0) + 2, isCursorVisible: true, isAlternateScreen: true)
    }
    let nonce = boxOf([Self.nonce])
    XCTAssertEqual(readingCapped(nonce), .cannotTell(.statusLineCut), "16 characters")
    let line = boxOf(["COMMANDOS-HANDOFF-END", Self.nonce])
    XCTAssertEqual(readingCapped(line), .mainConversation, "37 characters")
  }

  /// ⟲ Mutant: the first row's mark not read. The box scrolled back, with text below its last row: that isn't the write's end, and the caret isn't there. `↓` needs no rule of its own: even a caret right after it holds, as the mark isn't in the write's text.
  func testABoxScrolledBackHolds() throws {
    for size in Self.cappedSizes {
      let far = try capped("typed-up-far-\(size)")
      let marked = try XCTUnwrap(far.rows.firstIndex { $0.hasSuffix("↓") }, size)
      XCTAssertEqual(readingCapped(far), .cannotTell(.statusLineCut), size)
      let afterTheMark = PaneScreen(rows: far.rows, cursorRow: marked, cursorColumn: far.rows[marked].count, isCursorVisible: true, isAlternateScreen: true)
      XCTAssertEqual(readingCapped(afterTheMark), .cannotTell(.statusLineCut), "\(size): the caret after the mark")
    }
    // The caret one row up: the same rows, and no proof.
    XCTAssertEqual(readingCapped(try capped("typed-up-58x19")), .cannotTell(.statusLineCut))
    // The caret's rule alone: no mark, the caret moved.
    let typed = try capped("typed-58x19")
    let moved = PaneScreen(rows: typed.rows, cursorRow: typed.cursorRow, cursorColumn: 5, isCursorVisible: true, isAlternateScreen: true)
    XCTAssertEqual(readingCapped(moved), .cannotTell(.statusLineCut))
    // No up mark on a first row that doesn't start the text: not a scrolled box as captured.
    let unmarked = typed.replacing([8: "› files and decisions, open questions. End the handoff"])
    XCTAssertEqual(readingCapped(unmarked), .cannotTell(.statusLineCut))
  }

  /// ⟲ The guard this rule's whole point stands on: a `/side` conversation's box holding the very same text never passes, at either size, with its hint or with Codex's queue hint in that hint's place.
  func testASideConversationsBoxHoldingTheSameTextNeverPasses() throws {
    for size in Self.cappedSizes {
      let side = try capped("side-typed-\(size)")
      XCTAssertTrue(side.rows[side.rows.count - 1].contains("Side from"), size)
      XCTAssertEqual(side.rows[side.cursorRow], try capped("typed-\(size)").rows[try capped("typed-\(size)").cursorRow], "\(size): the same rows as main")
      XCTAssertEqual(readingCapped(side), .cannotTell(.statusLineCut), "\(size): the hint")
      let hidden = side.replacing([side.rows.count - 1: "  tab to queue message"])
      XCTAssertEqual(readingCapped(hidden), .cannotTell(.statusLineCut), "\(size): the queue hint")
    }
  }

  /// ⟲ A session that has had a V1 sub-agent holds on a cut row, this write's end or not: its box reads like main's. One whose sub-agents were all V2 goes on the same proof.
  func testASubAgentSessionKeepsItsRuleOnACappedBox() throws {
    let typed = try capped("typed-58x19")
    XCTAssertEqual(readingCapped(typed, had: true), .cannotTell(.statusLineCut))
    XCTAssertEqual(readingCapped(typed, had: true, everyV2: true), .mainConversation)
    // A V2 sub-agent's own frames, this write's text known: never main.
    for name in ["sub-v2-idle-40", "sub-v2-idle-65"] {
      guard case .subAgent = CodexScreenReader.read(try screen(name), hasHadSubAgent: true, threadName: Self.long, ownWriteStart: "CommandOS", ownWriteText: Self.request) else {
        return XCTFail(name)
      }
    }
  }

  /// A paste's text, as the pane keeps it.
  func testAPastesTextHasNoMarkers() {
    let paste = { (text: String) in PromptInjection.pasteStart + Data(text.utf8) + PromptInjection.pasteEnd }
    XCTAssertEqual(MonitorInjectionPane.text(ofPaste: paste("CommandOS rotation a: b")), "CommandOS rotation a: b")
    XCTAssertEqual(MonitorInjectionPane.text(ofPaste: Data("plain".utf8)), "plain")
  }

  // MARK: A /side conversation

  /// The message's display evidence needs the anchored footer. The raw reader and its hold keep their own rules.
  func testNarrowSideDisplayEvidenceDoesNotChangeTheWriteHold() throws {
    let now = Date(timeIntervalSince1970: 1_000)
    for name in ["side-65", "side-draft-65", "side-turned-65"] {
      let shown = try screen(name)
      let raw = reading(shown, own: true)
      XCTAssertEqual(raw, .cannotTell(.statusLineCut), name)
      XCTAssertTrue(CodexScreenReader.hasAnchoredSideFooterForMessage(shown), name)
      XCTAssertEqual(CodexScreenReader.hold(for: raw, lastKeyAt: now, now: now), .codexScreenUnclear(.statusLineCut), name)
    }
    let side = try screen("side-65")
    XCTAssertTrue(CodexScreenReader.hasAnchoredSideFooterForMessage(side.replacing([side.cursorRow: "› x"])), "the footer identifies a side box with a draft")
    XCTAssertFalse(CodexScreenReader.hasAnchoredSideFooterForMessage(side.replacing([side.rows.count - 1: "  tab to queue message"])), "the placeholder alone is no display proof")
    XCTAssertFalse(CodexScreenReader.hasAnchoredSideFooterForMessage(try screen("main-65")), "the genuine narrow main box")
    XCTAssertFalse(CodexScreenReader.hasAnchoredSideFooterForMessage(try screen("main-hidden-65")), "a main box after a side was hidden")
  }

  func testCodex0171ArchiveFooterIdentifiesOnlyTheSideConversationForMessages() throws {
    let path = "codex/side-footer-0171.txt"
    for name in ["side", "side-draft"] {
      let side = try CodexScreenFixture.screen(name, in: path)
      XCTAssertEqual(reading(side), .cannotTell(.inputBoxHidden), name)
      XCTAssertTrue(CodexScreenReader.hasAnchoredSideFooterForMessage(side), name)
      let differentFooter = side.replacing([side.rows.count - 1: "  Side from main thread · ⌃/ to switch · another action"])
      XCTAssertFalse(CodexScreenReader.hasAnchoredSideFooterForMessage(differentFooter), name)
    }
    for name in ["main", "main-draft"] {
      let main = try CodexScreenFixture.screen(name, in: path)
      XCTAssertFalse(CodexScreenReader.hasAnchoredSideFooterForMessage(main), name)
    }
  }

  func testNative65ColumnFooterAndMainDraftControls() throws {
    let path = "codex/issue89-native-65.txt"
    for name in ["side", "side-draft"] {
      let shown = try CodexScreenFixture.screen(name, in: path)
      XCTAssertEqual(reading(shown), .cannotTell(.inputBoxHidden), name)
      XCTAssertTrue(CodexScreenReader.hasAnchoredSideFooterForMessage(shown), name)
    }
    for name in ["main", "main-draft", "main-draft-side-words", "main-draft-cursor-at-start", "main-draft-side-words-cursor-at-start"] {
      XCTAssertFalse(CodexScreenReader.hasAnchoredSideFooterForMessage(try CodexScreenFixture.screen(name, in: path)), name)
    }
  }

  func testSideFooterRequiresTheWholeSettledInputShape() throws {
    let side = try CodexScreenFixture.screen("side-draft", in: "codex/issue89-native-65.txt")
    let check = CodexScreenReader.hasAnchoredSideFooterForMessage
    let footer = side.rows.count - 1
    XCTAssertFalse(check(side.replacing([footer: "  Side from main thread · ⌃/ to sw"])), "incomplete switch hint")
    XCTAssertFalse(check(side.replacing([footer: "  Side from main thread · ⌃/ to switch · unexpected"])), "unknown suffix")
    XCTAssertFalse(check(side.replacing([footer - 3: "not blank"])), "missing separator")
    XCTAssertFalse(check(side.replacing([footer - 2: "not a status"])), "malformed status")
    XCTAssertFalse(check(side.replacing([side.cursorRow - 1: "not blank"])), "missing upper separator")
    XCTAssertFalse(check(side.with(cursorVisible: false)))
    XCTAssertFalse(check(side.with(alternateScreen: false)))
    XCTAssertFalse(check(PaneScreen(rows: side.rows, cursorRow: side.cursorRow, cursorColumn: side.cursorColumn, isCursorVisible: true, isAlternateScreen: true, isRedrawing: true)))
    XCTAssertFalse(check(PaneScreen(rows: side.rows, cursorRow: 0, cursorColumn: 2, isCursorVisible: true, isAlternateScreen: true)))
    for (seconds, feed) in [(0.2, ViewFeed.Snapshot(framesHanded: 1, framesFed: 1, fedBytes: 1, secondsSinceFed: 0, secondsOldestInFlight: nil)),
                            (3.0, ViewFeed.Snapshot(framesHanded: 2, framesFed: 1, fedBytes: 1, secondsSinceFed: 0, secondsOldestInFlight: 0.1))] {
      let facts = ViewFacts(
        columns: 65, rows: side.rows.count, ptyColumns: 65, ptyRows: side.rows.count,
        topVisibleRow: 0, bufferBase: 0, feed: feed,
        focus: .init(isFirstResponder: false, isWindowKey: false, isAppActive: false, isFocusReporting: false),
        secondsSinceSizeChange: seconds)
      let unsettled = PaneScreen(rows: side.rows, cursorRow: side.cursorRow, cursorColumn: side.cursorColumn,
                                 isCursorVisible: true, isAlternateScreen: true, view: facts)
      XCTAssertFalse(check(unsettled), "size or pending frame")
    }
  }

  /// ⟲ The mutant that matters most: a `/side` conversation keeps the thread's name and writes no record, so at a narrow width nothing in the row or the rollout
  /// tells it from main. Open, after a turn in it, with a draft, with this write's text in the box or not: never main.
  func testASideConversationIsNeverMainAtAnyWidth() throws {
    let names = ["side-open-120", "side-after-turn-120", "side-back-120", "side-draft-120", "side-draft-40", "side-draft-65"]
      + Self.widths.flatMap { ["side-\($0)", "side-turned-\($0)"] }
    for name in names {
      let shown = try screen(name)
      for own in [false, true] {
        for title in [Self.short, nil] {
          XCTAssertNotEqual(reading(shown, name: title, own: own), .mainConversation, "\(name) own \(own) title \(title ?? "none")")
        }
      }
      XCTAssertFalse(CodexScreenReader.showsIdleMainBox(shown, hasHadSubAgent: false, threadName: Self.short), name)
    }
  }

  /// ⟲ The side's hint alone holds: were Codex to draw main's words in a side conversation's box, or the owner to type them and move the caret back.
  func testTheSideHintAloneHolds() throws {
    let side = try screen("side-65")
    let words = side.replacing([side.cursorRow: "› Ask Codex to do anything"])
    XCTAssertEqual(reading(words), .cannotTell(.statusLineCut))
    XCTAssertEqual(reading(try screen("side-draft-65"), own: true), .cannotTell(.statusLineCut))
  }

  /// ⟲ The side's own words alone hold: Codex's queue hint can push its hint off a narrow row (`footer.rs`). That is why the hint's absence proves nothing.
  func testTheSidesOwnWordsAloneHold() throws {
    let side = try screen("side-65")
    let noHint = side.replacing([side.rows.count - 1: "  tab to queue message"])
    XCTAssertEqual(reading(noHint, own: true), .cannotTell(.statusLineCut))
  }

  // MARK: Sub-agents

  /// ⟲ A V2 sub-agent's view at every width, its label cut or not, whatever the records say.
  func testASubAgentIsNeverMainAtAnyWidth() throws {
    for name in ["sub-v2-120", "sub-v2-idle-120", "sub-v2-idle-40", "sub-v2-idle-65"] + Self.widths.map({ "sub-v2-\($0)" }) {
      for had in [false, true] {
        for own in [false, true] {
          let read = reading(try screen(name), had: had, name: Self.long, own: own)
          guard case .subAgent = read else { return XCTFail("\(name) had \(had) own \(own) read \(read)") }
        }
      }
    }
  }

  /// ⟲ A session that has had a sub-agent holds on any cut row, this write's or not: a V1 sub-agent's box reads like main's, so nothing on screen proves main. A whole
  /// row's label does.
  func testASessionThatHadASubAgentHoldsOnACutRow() throws {
    for name in ["long-main-labeled-40", "long-main-labeled-65", "long-main-labeled-100", "long-main-labeled-idle-40", "long-main-labeled-idle-65"] {
      for own in [false, true] {
        XCTAssertEqual(reading(try screen(name), had: true, name: Self.long, own: own), .cannotTell(.statusLineCut), name)
      }
    }
    XCTAssertEqual(reading(try screen("long-main-labeled-idle-120"), had: true, name: Self.long), .mainConversation)
    // A V1 sub-agent's screen, 0.161.0's capture, with its row cut as Codex cuts it.
    let v1 = try CodexScreenFixture.screen("v1-subagent-idle")
    let cut = v1.replacing([38: "  GPT-5.5 medium · /private/tmp/commandos-probe/cx9-v1work · Fix the lo…"])
    XCTAssertEqual(reading(cut, had: true, name: "Fix the login bug"), .cannotTell(.statusLineCut))
  }

  // MARK: The row

  /// ⟲ A cut row must be a copy of this thread's own, by the whole row's rule: it breaks off in a folder, this thread's name or main's label.
  func testACutRowMustBeACopyOfThisThreadsOwn() throws {
    let start = "  GPT-6-Luna low · /private/tmp/corc-cx/gaps/repo"
    for held in [
      "\(start) · Other na…", "\(start) · Ag…", "\(start) · Agent…", "\(start) · Run sleep command · Ag…", "\(start) · Run sleep command · Peirce…",
      "\(start) · Run sleep command · Main [other…", "  GPT-6-Luna l…", "  GPT-6-Luna low ·…", "  GPT-6-Luna low · …", "  GPT-6-Luna low · Peirce · …",
      "  GPT-6-Luna low · Pei…", "  /private/tmp/corc-cx…", "  GPT-6-Luna… · /private/tmp/corc-cx/gaps/repo · Run sleep command",
    ] {
      XCTAssertEqual(reading(try row(held)), .cannotTell(.statusLineCut), held)
    }
    for main in [
      "\(start) · Run sleep co…", "\(start) · R…", "\(start) · Run sleep command…", "\(start) · Run sleep command ·…", "\(start) · Run sleep command · …",
      "\(start) · Run sleep command · Main [d…", "\(start) · Main [d…", "\(start)…", "\(start) ·…", "\(start) · …", "  GPT-6-Luna low · /p…", "  GPT-6-Luna low · ~/Pro…",
    ] {
      XCTAssertEqual(reading(try row(main)), .mainConversation, main)
    }
  }

  /// ⟲ A name Corc hasn't read says nothing: a row cut in a name it can't compare holds. Cut in the folder, no name is at stake.
  func testAnUnreadNameHoldsARowCutInTheName() throws {
    XCTAssertEqual(reading(try screen("main-65"), name: nil), .cannotTell(.statusLineCut))
    XCTAssertEqual(reading(try screen("main-40"), name: nil), .mainConversation)
  }

  /// ⟲ An owner's draft of the same words is no empty box: the caret stands after them. Before the first turn too.
  func testADraftOfTheBoxsWordsIsNoEmptyBox() throws {
    let main = try screen("main-65")
    let draft = PaneScreen(
      rows: main.rows, cursorRow: main.cursorRow, cursorColumn: 26, isCursorVisible: true, isAlternateScreen: true)
    XCTAssertEqual(reading(draft), .cannotTell(.statusLineCut))
    let wrapped = main.replacing([main.cursorRow - 1: "› Ask Codex to do anything", main.cursorRow: "  more"])
    XCTAssertEqual(reading(wrapped), .cannotTell(.statusLineCut))
  }

  /// ⟲ The owner's key still holds a main reading off a cut row, as the effort animation's rows need (review-cx9 DELTA 4).
  func testAKeyStillHoldsACutRowsMainReading() throws {
    let now = Date(timeIntervalSince1970: 1_000)
    let read = reading(try screen("main-65"))
    XCTAssertEqual(read, .mainConversation)
    XCTAssertEqual(CodexScreenReader.hold(for: read, lastKeyAt: now.addingTimeInterval(-1), now: now), .codexScreenUnclear(.keyJustPressed))
    XCTAssertNil(CodexScreenReader.hold(for: read, lastKeyAt: now.addingTimeInterval(-10), now: now))
  }
}
