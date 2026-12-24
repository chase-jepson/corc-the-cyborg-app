import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// CX8j, live 1 of 5 (`docs/evidence/codex-live-cx8i-2026-11-05.md`, finding 2): a Codex pane can hold a message whose body shows on its screen, because the nonce's bytes have holes. Codex draws by cell diff, and a body's paste redraws rows the
/// line's paste held, so a cell that already holds the right character gets no byte, and both copies of the nonce can break. The text stayed in the box, and nothing more was typed until the owner acted. Real 0.166.0 writes from the stand-in
/// (`codex/cx8j-holed-writes.jsonl`: each write's frame, and every byte since its line's mark), the real reader, the real guard.
final class CodexHoledEchoTests: XCTestCase {
  private struct Write: Decodable {
    let name: String
    let cols: Int
    let height: Int
    let line: String
    let frame: String
    let rows: [String]
    let cursor: [Int]
    let hidden: Bool
    let bytes: String

    var screen: PaneScreen {
      PaneScreen(rows: rows, cursorRow: cursor[0], cursorColumn: cursor[1], isCursorVisible: !hidden, isAlternateScreen: true)
    }
  }

  private static let path = "codex/cx8j-holed-writes.jsonl"
  private static let boxes = "codex/cx8h-message-box-screens.txt"
  private static let title = "Run sleep command"
  private static let sender = "codex·personal·gpt-6-luna"
  /// Boxes that scrolled, down to 30x13 and up to 123 columns, and two that didn't: no width is safe (the sweep: 85 of 711 writes held on their bytes alone, 19 of them at 100 columns or more).
  private static let holed = ["main-short-39x19", "main-para-36x19", "main-long-57x19", "main-long-123x19", "main-short-30x13", "main-short-72x19", "main-short-45x30"]
  private let missing = WithholdReason.outputBodyMissing
  private let enter = EnterGuard.Decision.sendEnter(Data([0x0D]))

  private func writes() throws -> [String: Write] {
    let text = String(decoding: try Fixture.data(Self.path), as: UTF8.self)
    let all = try text.split(separator: "\n").map { try JSONDecoder().decode(Write.self, from: Data($0.utf8)) }
    return Dictionary(uniqueKeysWithValues: all.map { ($0.name, $0) })
  }

  /// The write as Corc makes it, from the real builders: it must be the text the run pasted.
  private func injection(of write: Write, file: StaticString = #filePath, line: UInt = #line) throws -> PromptInjection {
    let id = String(write.line.dropFirst("CommandOS message ".count).prefix(16))
    let nonce = String(write.frame.dropFirst("CommandOS body ".count).prefix(16))
    let body = write.frame.components(separatedBy: "\n").dropFirst(2).dropLast().joined(separator: "\n")
    let made = try PromptInjection.make(
      line: try LegacyWords.preface(id: id, sender: Self.sender).get(),
      body: try LegacyWords.framing(try PromptSanitizer.sanitizeBody(body).get(), nonce: nonce).get()
    ).get()
    XCTAssertEqual(made.line.text, write.line, file: file, line: line)
    XCTAssertEqual(made.body?.text, write.frame, file: file, line: line)
    return made
  }

  private func kept(_ injection: PromptInjection) throws -> String {
    MonitorInjectionPane.drawn(ofPaste: injection.lineWrite) + MonitorInjectionPane.drawn(ofPaste: try XCTUnwrap(injection.bodyWrite))
  }

  private func read(_ screen: PaneScreen, text: String?) -> CodexScreenReading {
    CodexScreenReader.read(screen, hasHadSubAgent: false, threadName: Self.title, ownWriteStart: text == nil ? nil : "CommandOS", ownWriteText: text)
  }

  private func atPrompt() -> AgentInputStateMachine {
    AgentInputStateMachine(subscription: .codexPersonal, generation: 1).applying([
      signal(.turnStarted(), at: 1), signal(.promptRecorded(markers: []), at: 1.1),
      signal(.turnEnded(TurnEnd(replyHead: "ok", replyLength: 2)), at: 5),
    ])
  }

  /// The pane's output: ready for a paste, then these bytes since the line's mark.
  private func output(_ bytes: Data) -> (mark: TerminalModeTracker.Mark, terminal: TerminalModeTracker) {
    let start = TerminalModeTracker.readyForPaste()
    return (start.mark, start.feeding(bytes, at: Clock.at(10.1)))
  }

  private func decide(
    _ injection: PromptInjection, bytes: Data, screen: PaneScreen, reading: CodexScreenReading, kind: WriteKind = .message, machine: AgentInputStateMachine? = nil
  ) -> EnterGuard.Decision {
    let shown = output(bytes)
    return EnterGuard.decide(
      machine: machine ?? atPrompt(), kind: kind, injection: injection, pasteStartedAt: Clock.at(10), pasteMark: shown.mark, now: Clock.at(10.5),
      context: openContext(terminal: shown.terminal, codexScreen: reading), screen: screen, boxBefore: nil)
  }

  private func echo(
    _ injection: PromptInjection, bytes: Data, screen: PaneScreen, reading: CodexScreenReading?, kind: WriteKind = .message
  ) -> String? {
    let shown = output(bytes)
    return EchoCheck.problem(.whole, of: injection, kind: kind, provider: .codex, since: shown.mark, terminal: shown.terminal, screen: screen, boxBefore: nil, reading: reading)
  }

  // MARK: The report

  /// ⟲ The report, on real bytes: both copies of the nonce broke, the bytes alone hold the write, and the rows prove it. Mutant: the screen's proof off.
  func testAMessageWhoseNonceHasHolesGetsItsEnter() throws {
    let all = try writes()
    for name in Self.holed {
      let write = try XCTUnwrap(all[name], name)
      let made = try injection(of: write)
      let bytes = try XCTUnwrap(Data(base64Encoded: write.bytes))
      let shown = output(bytes)
      XCTAssertFalse(PasteEcho.bodyShown(made, provider: .codex, in: try XCTUnwrap(shown.terminal.visibleText(since: shown.mark))), "\(name): the bytes have holes")
      XCTAssertTrue(PasteEcho.lineShown(made, in: try XCTUnwrap(shown.terminal.visibleText(since: shown.mark))), name)
      let reading = read(write.screen, text: try kept(made))
      XCTAssertEqual(reading, .mainConversation, name)
      XCTAssertEqual(write.screen.rows.contains { $0.hasSuffix("↑") }, !["main-short-72x19", "main-short-45x30"].contains(name), "\(name): the shape this list claims")
      XCTAssertEqual(echo(made, bytes: bytes, screen: write.screen, reading: nil), missing, "\(name): with no reading, the bytes alone speak")
      XCTAssertEqual(decide(made, bytes: bytes, screen: write.screen, reading: reading), enter, name)
    }
  }

  /// ⟲ Bytes or screen: a write whose bytes hold the nonce passes as it did, on any frame. Mutant: the bytes no longer asked.
  func testWholeBytesStillPassOnTheirOwn() throws {
    let made = try injection(of: try XCTUnwrap(try writes()["main-short-39x19"]))
    let bytes = Data((made.line.text + (made.body?.text ?? "")).utf8)
    let blank = PaneScreen(rows: Array(repeating: "", count: 19), cursorRow: 0, cursorColumn: 0, isCursorVisible: true, isAlternateScreen: true)
    XCTAssertNil(echo(made, bytes: bytes, screen: blank, reading: .mainConversation))
    XCTAssertNil(echo(made, bytes: bytes, screen: blank, reading: nil))
  }

  /// ⟲ A box that didn't scroll proves it by all its rows: the line, the body, nothing else. Mutant: the end of the rows is enough, so a stranger's text in front of the write would pass.
  func testABoxThatDidntScrollMustHoldThisWriteAlone() throws {
    let write = try XCTUnwrap(try writes()["main-short-120x19"])
    let screen = write.screen
    let made = try injection(of: write)
    let holes = Data(made.line.text.utf8)
    XCTAssertFalse(screen.rows.contains { $0.hasSuffix("↑") }, "the box didn't scroll")
    XCTAssertNil(echo(made, bytes: holes, screen: screen, reading: .mainConversation))
    let prompt = try XCTUnwrap(screen.rows.firstIndex { $0.hasPrefix("› CommandOS message") })
    let inFront = screen.replacing([prompt: "› DRAFT " + screen.rows[prompt].dropFirst(2)])
    XCTAssertEqual(echo(made, bytes: holes, screen: inFront, reading: .mainConversation), missing)
    XCTAssertNil(echo(made, bytes: holes, screen: inFront, reading: .mainConversation, kind: .deliverNow), "Deliver Now takes what the owner left in front of it")
  }

  /// The same frame through a view of `columns`, as a real pane reads it (`TerminalViewStore.screen`).
  private func viewed(_ screen: PaneScreen, columns: Int) -> PaneScreen {
    let facts = ViewFacts(
      columns: columns, rows: screen.rows.count, ptyColumns: columns, ptyRows: screen.rows.count, topVisibleRow: 0, bufferBase: 0, feed: ViewFeed().snapshot(at: 0),
      focus: .init(isFirstResponder: false, isWindowKey: false, isAppActive: false, isFocusReporting: false))
    return PaneScreen(rows: screen.rows, cursorRow: screen.cursorRow, cursorColumn: screen.cursorColumn, isCursorVisible: true, isAlternateScreen: true, view: facts)
  }

  /// ⟲ Mutant: the pane's width not asked. Found by the sweep, 1 of 711: a short body at 39x30. The box didn't scroll, its last row fills the width, so the caret stands on the next row, and the prompt row wraps short of that width. Only the view can say. With no view the rows can't say, and the bytes decide. A row that doesn't fill the width still holds.
  func testAFullLastRowInABoxThatDidntScrollAsksThePanesWidth() throws {
    let write = try XCTUnwrap(try writes()["main-short-39x30"])
    let made = try injection(of: write)
    let holes = Data(made.line.text.utf8)
    XCTAssertEqual(write.screen.rows[write.screen.cursorRow], "", "the caret is on the next row")
    XCTAssertEqual(write.screen.cursorColumn, 2)
    XCTAssertNil(echo(made, bytes: holes, screen: viewed(write.screen, columns: write.cols), reading: .mainConversation))
    XCTAssertEqual(echo(made, bytes: holes, screen: write.screen, reading: .mainConversation), missing, "no view")
    XCTAssertEqual(echo(made, bytes: holes, screen: viewed(write.screen, columns: write.cols + 1), reading: .mainConversation), missing, "not full")
  }

  /// ⟲ Mutant: `takesTextBefore` read as true, or Deliver Now's rule asked of the end alone. What follows the write isn't the write's end, on either kind.
  func testRowsPastTheWritesEndDontPass() throws {
    let write = try XCTUnwrap(try writes()["main-short-120x19"])
    let screen = write.screen
    let made = try injection(of: write)
    let holes = Data(made.line.text.utf8)
    let after = screen.replacing([screen.cursorRow: screen.rows[screen.cursorRow] + " more"])
    let moved = PaneScreen(rows: after.rows, cursorRow: after.cursorRow, cursorColumn: after.rows[after.cursorRow].count, isCursorVisible: true, isAlternateScreen: true)
    XCTAssertEqual(echo(made, bytes: holes, screen: moved, reading: .mainConversation), missing)
    XCTAssertEqual(echo(made, bytes: holes, screen: moved, reading: .mainConversation, kind: .deliverNow), missing)
  }

  // MARK: What must never pass

  /// A write with `body`'s text, as the box frames were drawn, its bytes holed: no copy of its nonce.
  private func boxWrite(_ body: String) throws -> PromptInjection {
    let line = try LegacyWords.preface(id: "9f3a1c7e", sender: "corc·personal").get()
    let framed = try LegacyWords.framing(try PromptSanitizer.sanitizeBody(body).get(), nonce: "b1c2d3e4f5a60718").get()
    return try PromptInjection.make(line: line, body: framed).get()
  }

  private var shortBody: PromptInjection { get throws { try boxWrite("PONG please.") } }

  private func holedBytes(_ made: PromptInjection) throws -> Data {
    let body = try XCTUnwrap(made.body)
    let holes = body.text.replacingOccurrences(of: body.nonce, with: body.nonce.prefix(5) + "\u{1B}[9;9H" + body.nonce.dropFirst(6))
    return Data((made.line.text + holes).utf8)
  }

  private func framesNamed(_ prefix: String) throws -> [(String, PaneScreen)] {
    try CodexScreenFixture.screens(in: Self.boxes)
      .filter { $0.key.hasPrefix(prefix + "-") && $0.key.dropFirst(prefix.count + 1).first?.isNumber == true }
      .sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
  }

  /// ⟲ Mutant: the proof compares the pasted text, not what the box draws. Past Codex's inline limit a body shows as its placeholder, and the rows prove it by that, with no placeholder in the bytes. The sweep never had such a body, so this pins it, on real frames.
  func testACollapsedBodyProvesByItsPlaceholder() throws {
    let made = try boxWrite(Array(repeating: "The build passed on the second try after the fixture moved.", count: 20).joined(separator: " "))
    let shown = try framesNamed("collapsed")
    XCTAssertEqual(shown.count, 12)
    for (name, screen) in shown {
      XCTAssertNil(echo(made, bytes: Data(made.line.text.utf8), screen: screen, reading: .mainConversation), name)
    }
  }

  /// ⟲ The control: this write's holed bytes do get their Enter on main's frames, so the holds below come from what they test.
  func testTheControlMainsFramesPass() throws {
    let made = try shortBody
    let bytes = try holedBytes(made)
    let shown = try framesNamed("short")
    XCTAssertEqual(shown.count, 12)
    for (name, screen) in shown {
      XCTAssertEqual(decide(made, bytes: bytes, screen: screen, reading: read(screen, text: try kept(made))), enter, name)
    }
  }

  /// ⟲ Mutant: `/side`'s hint not asked in the proof. The same pastes in a `/side` box: the guard holds, on what the reader says. And past the reader, on a reading of main the rows still refuse it.
  func testASideBoxNeverPasses() throws {
    let made = try shortBody
    let bytes = try holedBytes(made)
    let shown = try framesNamed("side-short")
    XCTAssertGreaterThanOrEqual(shown.count, 12)
    for (name, screen) in shown {
      XCTAssertFalse(decide(made, bytes: bytes, screen: screen, reading: read(screen, text: try kept(made))).isSend, name)
      XCTAssertEqual(echo(made, bytes: bytes, screen: screen, reading: .mainConversation), missing, name)
    }
  }

  /// ⟲ Mutant: the queue hint not asked in the proof. A turn runs in a `/side` conversation, and at 40 to 65 columns the hint row shows only the queue hint, so nothing else tells that box from main's. It holds at every width.
  func testASideBoxWithItsHintPushedOffNeverPasses() throws {
    let made = try shortBody
    let bytes = try holedBytes(made)
    let shown = try framesNamed("side-queue")
    XCTAssertEqual(shown.count, 8)
    for (name, screen) in shown {
      XCTAssertFalse(decide(made, bytes: bytes, screen: screen, reading: read(screen, text: try kept(made))).isSend, name)
      XCTAssertEqual(echo(made, bytes: bytes, screen: screen, reading: .mainConversation), missing, name)
    }
    // Scrolled, with only the queue hint: main's own frame gets it, and it holds too.
    let scrolled = try XCTUnwrap(try framesNamed("short").first { $0.0 == "short-58x19" }?.1)
    let queued = scrolled.replacing([scrolled.rows.count - 1: "  tab to queue message"])
    XCTAssertEqual(echo(made, bytes: bytes, screen: queued, reading: .mainConversation), missing)
  }

  /// ⟲ Mutant: the reading not asked. The rows hold this write, and the reader says a sub-agent's view, or that it can't tell: neither passes on the rows.
  func testOnlyAMainReadingMayPass() throws {
    let made = try shortBody
    let bytes = try holedBytes(made)
    let screen = try CodexScreenFixture.screen("short-58x19", in: Self.boxes)
    for reading: CodexScreenReading? in [.subAgent(label: "Peirce [worker]"), .subAgent(label: nil), .cannotTell(.statusLineCut), .cannotTell(.sizeSettling), .approval(.exec), nil] {
      XCTAssertEqual(echo(made, bytes: bytes, screen: screen, reading: reading), missing, "\(String(describing: reading))")
    }
    XCTAssertNil(echo(made, bytes: bytes, screen: screen, reading: .mainConversation))
  }

  /// ⟲ Mutant: a scrolled box's rows matched anywhere in the write. The line alone isn't the write's end, however it scrolled: the body hasn't shown.
  func testTheLineAloneIsNoBody() throws {
    let made = try shortBody
    let bytes = Data(made.line.text.utf8)
    let shown = try framesNamed("line")
    XCTAssertEqual(shown.count, 12)
    for (name, screen) in shown {
      XCTAssertEqual(echo(made, bytes: bytes, screen: screen, reading: .mainConversation), missing, name)
    }
  }

  /// ⟲ Another body, or the same body under another nonce: rows that aren't this write's hold.
  func testAnotherWritesRowsHold() throws {
    let screen = try CodexScreenFixture.screen("short-58x19", in: Self.boxes)
    let other = try boxWrite("PONG never.")
    XCTAssertEqual(echo(other, bytes: try holedBytes(other), screen: screen, reading: .mainConversation), missing)
    let line = try LegacyWords.preface(id: "9f3a1c7e", sender: "corc·personal").get()
    let framed = try LegacyWords.framing(try PromptSanitizer.sanitizeBody("PONG please.").get(), nonce: "ffffffffffffffff").get()
    let renonced = try PromptInjection.make(line: line, body: framed).get()
    XCTAssertEqual(echo(renonced, bytes: try holedBytes(renonced), screen: screen, reading: .mainConversation), missing)
  }

  /// ⟲ Mutant: the caret not asked. The right rows with the caret elsewhere: a key moved it, or something else is in the box.
  func testTheCaretMustStandRightAfterTheText() throws {
    let write = try XCTUnwrap(try writes()["main-short-120x19"])
    let made = try injection(of: write)
    let screen = write.screen
    let elsewhere = PaneScreen(rows: screen.rows, cursorRow: screen.cursorRow, cursorColumn: screen.cursorColumn - 1, isCursorVisible: true, isAlternateScreen: true)
    XCTAssertEqual(echo(made, bytes: Data(made.line.text.utf8), screen: elsewhere, reading: .mainConversation), missing)
  }

  /// ⟲ A key since the paste holds, whatever the rows say, in its own words: the screen's proof stands on "no key since".
  func testAKeySinceStopsItFirst() throws {
    let made = try shortBody
    let screen = try CodexScreenFixture.screen("short-58x19", in: Self.boxes)
    let typed = atPrompt().recordingUserInput(at: Clock.at(10.2), isSubmitKey: false)
    let decision = decide(made, bytes: try holedBytes(made), screen: screen, reading: read(screen, text: try kept(made)), machine: typed)
    XCTAssertFalse(decision.isSend)
  }

  /// ⟲ Claude's rule stays as it was. A Claude pane's message reads its own screen rule, and no reading of Codex's can pass it.
  func testAClaudePaneIsUntouched() throws {
    let made = try shortBody
    let screen = try CodexScreenFixture.screen("short-58x19", in: Self.boxes)
    let shown = output(try holedBytes(made))
    let claude = EchoCheck.problem(.whole, of: made, kind: .message, provider: .claude, since: shown.mark, terminal: shown.terminal, screen: screen, boxBefore: .empty, reading: .mainConversation)
    XCTAssertNotNil(claude)
    XCTAssertNotEqual(claude, missing, "its own rule's words")
  }
}
