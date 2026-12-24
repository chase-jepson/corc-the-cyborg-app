import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// lane-paste, end to end: a message through the real monitor, `MonitorInjectionPane` and
/// `PaneInjectionRunner` into a pane that answers each paste with the bytes Claude 2.1.296 wrote for that
/// delivery (`ClaudePasteEchoFixture`) and shows the screen of that moment. The harness has no PTY and no
/// width of its own: the width is in the replayed bytes and screens.
final class ClaudePasteEchoMonitorTests: XCTestCase {
  private var folders: [TempFolder] = []

  override func tearDown() {
    folders.forEach { $0.remove() }
    folders = []
    super.tearDown()
  }

  /// Claude's side of the pane: the captured output up to each moment of one delivery, and that moment's
  /// screen.
  private final class ReplayedClaude: PaneOutputSource, @unchecked Sendable {
    private let lock = NSLock()
    private var frames: [PaneOutput.Frame] = []
    private var shown: PaneScreen
    private let segments: [Data]
    private let screens: [PaneScreen]
    private var stage = 0
    private var hasFired = false

    /// - Parameters:
    ///   - lineHole: the line's echo comes with one cell of each id skipped, as Claude skips a cell that
    ///     already holds the character.
    ///   - before: what the pane shows before the write, when not the capture's own screen of that moment.
    ///   - isOneLine: the write has no body: the capture holds `before` and `whole` only.
    ///   - echo: the bytes of the paste's answer, when the write's text is not the capture's.
    init(capture name: String, delivery: String?, lineHole: Bool, before: PaneScreen?, isOneLine: Bool, echo: Data? = nil) throws {
      let capture = try ClaudePasteEchoFixture.capture(name)
      let bytes = try ClaudePasteEchoFixture.bytes(name)
      let moments = (isOneLine ? ["before", "whole"] : ["before", "line", "whole"])
        .map { ClaudePasteEchoFixture.point(name, delivery, $0) }
      let offsets = [0] + (try moments.map { try capture.offset($0) })
      var segments = zip(offsets, offsets.dropFirst()).map { bytes.subdata(in: $0..<$1) }
      if lineHole {
        let id = try ClaudePasteEchoFixture.messageID()
        let holed = "\(id.prefix(8))\u{1B}[1C\(id.dropFirst(9))"
        let echo = String(decoding: segments[1], as: UTF8.self)
        XCTAssertTrue(echo.contains(id))
        segments[1] = Data(echo.replacingOccurrences(of: id, with: holed).utf8)
      }
      if let echo { segments[1] = echo }
      self.segments = segments
      screens = try [before ?? ClaudePasteEchoFixture.screen(moments[0])] + moments.dropFirst().map { try ClaudePasteEchoFixture.screen($0) }
      shown = screens[0]
      // The prompt as it stood before the write, drawn a while ago: the output is quiet now.
      frames = [PaneOutput.Frame(sequence: 0, bytes: segments[0], at: Date().addingTimeInterval(-5))]
    }

    /// Claude's answer to the injector's write `index` (0 the line's paste, 1 the body's).
    func answer(write index: Int) {
      guard index + 1 < segments.count else { return }
      lock.withLock {
        frames.append(PaneOutput.Frame(sequence: UInt64(frames.count), bytes: segments[index + 1], at: Date()))
        shown = screens[index + 1]
        stage = index + 1
      }
    }

    /// True once, at the first look after the last paste's answer: the look the CR is decided on.
    func isFirstLookAtTheWholeWrite() -> Bool {
      lock.withLock {
        guard stage == screens.count - 1, !hasFired else { return false }
        hasFired = true
        return true
      }
    }

    var screen: PaneScreen { lock.withLock { shown } }

    /// Claude answered a paste: the screen shows the write.
    var hasAnswered: Bool { lock.withLock { stage > 0 } }

    func output(after cursor: UInt64?) -> PaneOutput {
      lock.withLock {
        let start = cursor.map { Int($0) + 1 } ?? 0
        return PaneOutput(frames: start < frames.count ? Array(frames[start...]) : [], missedFrames: false)
      }
    }

    var exitedAt: Date? { nil }
  }

  /// The fixture's write through a watched pane at its prompt after one past owner turn. `FakeTerminal`
  /// takes the writes and records the prompt at the CR; `ReplayedClaude` is what the pane shows.
  private func deliver(
    capture: String = "w58x40", delivery: String? = nil, kind: WriteKind = .message, showingItsScreen hasView: Bool = true,
    lineHole: Bool = false, before: PaneScreen? = nil, oneLine: AutomationWrite? = nil, dialogDuringTheLastLook: Bool = false,
    afterThePaste: (@Sendable (PaneScreen) -> PaneScreen)? = nil, everyScreen: (@Sendable (PaneScreen) -> PaneScreen)? = nil,
    withATeammate: Bool = false, echo: Data? = nil
  ) async throws -> (outcome: AutomationWriteOutcome, writes: [Data]) {
    let folder = try TempFolder()
    folders.append(folder)
    try folder.write("signals.jsonl", "")
    let terminal = FakeTerminal(spoolPath: folder.path("signals.jsonl"))
    try terminal.pastTurn()
    if withATeammate {
      // The past turn's end, listing a teammate that still runs (V1o: every lead `Stop` lists it).
      try terminal.hook(
        "Stop",
        ["prompt_id": "p0", "last_assistant_message": "Done.",
         "background_tasks": [["id": "tFAKE0001", "type": "teammate", "status": "running", "description": "v1o mate"]]],
        at: Date().addingTimeInterval(-1))
    }
    let claude = try ReplayedClaude(
      capture: capture, delivery: delivery, lineHole: lineHole, before: before, isOneLine: oneLine != nil, echo: echo)
    terminal.afterWrite = { claude.answer(write: $0) }
    let configuration = AgentPaneSignals.Configuration(
      agent: testAgent, generation: 1, subscription: testAccount, spoolPath: folder.path("signals.jsonl"),
      launchedAt: Date().addingTimeInterval(-60), launchVersion: "2.1.293", expectsStatusLine: false)
    let monitor = AgentPaneMonitors().watch(
      paneID: UUID(), configuration: configuration, source: claude, rolledSpoolPath: folder.path("signals.1.jsonl"),
      spoolCapBytes: 8 * 1024 * 1024)
    let pane = MonitorInjectionPane(
      monitor: monitor, writer: terminal, support: { SignalSupport() }, arbiter: { .granted },
      screen: {
        var shown = hasView ? claude.screen : nil
        if let afterThePaste, claude.hasAnswered { shown = shown.map(afterThePaste) }
        if let everyScreen { shown = shown.map(everyScreen) }
        // A permission prompt whose hook line lands while the screen is being read.
        if dialogDuringTheLastLook, claude.isFirstLookAtTheWholeWrite() {
          try? terminal.hook("PermissionRequest", ["tool_name": "Bash"])
        }
        return shown
      })
    let outcome = await PaneInjectionRunner(sleep: { try await Task.sleep(for: .seconds($0)) })
      .run(try oneLine ?? ClaudePasteEchoFixture.write(kind: kind), into: pane, writeAhead: NoWriteAhead())
    return (outcome, terminal.writes)
  }

  private let enterKey = Data([0x0D])

  /// The Enter was held for `reason`, and — the screen rule spoke — the outcome carries its last look, which
  /// read `reading` (lane-prec's `ScreenLook`).
  private func assertScreenHeld(
    _ outcome: AutomationWriteOutcome, _ reason: String, reading: String, before: String = "empty",
    file: StaticString = #filePath, line: UInt = #line
  ) {
    guard case .uncertain(let held, enterSent: false, let look) = outcome else {
      return XCTFail("\(outcome)", file: file, line: line)
    }
    XCTAssertEqual(held, reason, file: file, line: line)
    XCTAssertEqual(look?.facts.words["reading"], reading, file: file, line: line)
    XCTAssertEqual(look?.facts.words["before"], before, file: file, line: line)
  }

  /// The capture's screen with `@v1o-mate` in its input box's top rule: a teammate's view (V1o V4), as the owner's
  /// click on the teammate's agent row opens it with no key CommandOS could see (V1o V7).
  private static func inATeammatesView(_ screen: PaneScreen) -> PaneScreen {
    guard let bottom = screen.rows.lastIndex(where: { $0.count >= 8 && $0.allSatisfy { $0 == "─" } }),
      let top = screen.rows[..<bottom].lastIndex(where: { $0.hasPrefix("────────") })
    else { return screen }
    let width = screen.rows[top].count
    let label = " @v1o-mate "
    return screen.replacing([top: String(repeating: "─", count: width - label.count - 1) + label + "─"])
  }

  /// ⟲ cl5a, R10/R11: the injector's own drain reads which conversation shows (`MonitorInjectionPane`). A message —
  /// and Deliver Now — into a pane whose screen shows a teammate's view is never typed: not one byte.
  func testAMessageIntoATeammatesViewIsNeverTyped() async throws {
    for kind in [WriteKind.message, .deliverNow] {
      let before = Self.inATeammatesView(try ClaudePasteEchoFixture.screen(ClaudePasteEchoFixture.point("w58x40", nil, "before")))
      XCTAssertEqual(ClaudeViewReader.read(before), .teammate(name: "v1o-mate"))
      let delivered = try await deliver(kind: kind, before: before)
      XCTAssertEqual(delivered.outcome, .notWritten(InjectionHold.claudeTeammateViewShown.text), "\(kind)")
      XCTAssertEqual(delivered.writes, [], "\(kind)")
    }
  }

  /// ⟲ cl5a: a teammate's view opened between the pastes — a click — is positive evidence: no body, no CR.
  func testATeammatesViewOpenedDuringTheWriteGetsNoEnter() async throws {
    let delivered = try await deliver(afterThePaste: Self.inATeammatesView)
    guard case .uncertain(let reason, enterSent: false, _) = delivered.outcome else { return XCTFail("\(delivered.outcome)") }
    XCTAssertEqual(reason, InjectionHold.claudeTeammateViewShown.text)
    XCTAssertFalse(delivered.writes.contains(enterKey))
  }

  /// ⟲ review-cl5d M1: after the first byte a screen CommandOS can't read holds nothing. Here the agent list under the
  /// grown box shows no filled dot — its main row cut off (synthetic: the capture's mode line replaced by a teammate's
  /// row) — and the collapsed paste still takes its Enter. Holding there would open the breaker on every such write.
  func testAnUnclearScreenAfterThePasteStillTakesTheEnter() async throws {
    let unclear: @Sendable (PaneScreen) -> PaneScreen = { screen in screen.replacing([screen.rows.count - 1: "  ◯ v1o-mate  v1o mate              idle"]) }
    let whole = try ClaudePasteEchoFixture.screen(ClaudePasteEchoFixture.point("w58x40", nil, "whole"))
    XCTAssertEqual(ClaudeViewReader.read(unclear(whole)), .unclear)
    let delivered = try await deliver(afterThePaste: unclear)
    guard case .recorded = delivered.outcome else { return XCTFail("\(delivered.outcome)") }
    XCTAssertEqual(delivered.writes.last, enterKey)
  }

  /// The rotation's two one-line writes (`ClaudePasteEchoTests`): its handoff request and "Continue".
  private static func rotationWrites() throws -> [(AutomationWrite, delivery: String)] {
    let nonce = "0f1e2d3c4b5a6978"
    let text = LegacyWords.request(nonce: nonce)
    let request = AutomationWrite(kind: .handoffRequest, injection: PromptInjection(line: try PromptLine.replaying(text, marker: nonce).get()))
    let next = AutomationWrite(
      kind: .continuePrompt,
      injection: PromptInjection(
        line: try PromptLine.replaying("CommandOS rotation \(nonce): Continue with the next step from the handoff.", marker: nonce).get()))
    return [(request, "req"), (next, "cont")]
  }

  /// ⟲ review-cl5d MUST-1, end to end: a Claude pane off its full-screen view (screen reader mode keeps the classic
  /// view, CT-165), its every screen off the alternate screen. With no agent in the session the rotation's handoff
  /// request and "Continue" go in as they always did — read from the output, recorded. With a teammate alive each holds
  /// before its first byte, in its own words, and not one byte is typed.
  func testAPaneOffItsFullScreenViewTakesTheRotationsWritesUnlessAnAgentLives() async throws {
    let classic: @Sendable (PaneScreen) -> PaneScreen = { $0.with(alternateScreen: false) }
    for (write, delivery) in try Self.rotationWrites() {
      let free = try await deliver(capture: "rotation-w58x20", delivery: delivery, oneLine: write, everyScreen: classic)
      guard case .recorded = free.outcome else { return XCTFail("\(write.kind): \(free.outcome)") }
      XCTAssertEqual(free.writes.last, enterKey, "\(write.kind)")
      let held = try await deliver(
        capture: "rotation-w58x20", delivery: delivery, oneLine: write, everyScreen: classic, withATeammate: true)
      XCTAssertEqual(held.outcome, .notWritten(InjectionHold.claudeNotFullScreen.text), "\(write.kind)")
      XCTAssertEqual(held.writes, [], "\(write.kind)")
    }
  }

  /// ⟲ R1: at the QA pane's wrap the message goes in — two pastes, one CR, recorded.
  func testAMessageGoesInAtTheQAWidth() async throws {
    let delivered = try await deliver()
    guard case .recorded = delivered.outcome else { return XCTFail("\(delivered.outcome)") }
    XCTAssertEqual(delivered.writes.count, 3)
    XCTAssertEqual(delivered.writes.last, enterKey)
  }

  /// ⟲ The same hole in the line's own echo (a cell of each id skipped): the body is pasted after the
  /// screen showed the line, and the message goes in.
  func testALineWhoseIdHasAHoleInTheStreamStillGoesIn() async throws {
    let delivered = try await deliver(lineHole: true)
    guard case .recorded = delivered.outcome else { return XCTFail("\(delivered.outcome)") }
    XCTAssertEqual(delivered.writes.count, 3)
  }

  /// ⟲ Ruling 2, a 2x2 grid cell (58x20): Claude caps the box at 5 rows, so the first line has scrolled
  /// out when the placeholder shows. A part never counts: both pastes, no CR, and the reason names the
  /// proven pane size.
  func testAMessageWhoseTopScrolledOutOfTheBoxGetsNoEnter() async throws {
    let delivered = try await deliver(capture: "w58x20")
    assertScreenHeld(delivered.outcome, "Corc couldn't see all it pasted: this session's pane is under 58 columns or under 24 rows.", reading: "notWhole")
    XCTAssertEqual(delivered.writes.count, 2)
    XCTAssertFalse(delivered.writes.contains(enterKey))
  }

  /// ⟲ The headed failure, end to end: the same pane read from its output (a pane with no view; every
  /// pane before the fix) gets both pastes and no CR, after the whole echo wait. The reason is the output
  /// rule's own.
  func testTheSamePaneReadFromItsBytesAloneGetsNoEnter() async throws {
    let started = Date()
    let delivered = try await deliver(showingItsScreen: false)
    XCTAssertEqual(
      delivered.outcome, .uncertain("The pasted message body did not show in the session.", enterSent: false))
    XCTAssertEqual(delivered.writes.count, 2)
    XCTAssertFalse(delivered.writes.contains(enterKey))
    XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(started), PaneInjectionRunner.echoTimeout)
  }

  /// ⟲ A named session (review-paste's capture): the box under a top rule that holds the name. Seen empty,
  /// then ours: two pastes, one CR, recorded.
  func testAMessageGoesInInANamedSession() async throws {
    let delivered = try await deliver(capture: "named-w80x40", delivery: "named")
    guard case .recorded = delivered.outcome else { return XCTFail("\(delivered.outcome)") }
    XCTAssertEqual(delivered.writes.count, 3)
    XCTAssertEqual(delivered.writes.last, enterKey)
  }

  /// ⟲ b6 ruling, the check stands alone (review-paste's capture, 115x16): the box held a draft before
  /// write 1a, and afterwards Claude's capped box shows exactly the write — the draft scrolled out above
  /// it. The runner looked before it wrote: no body, no CR.
  func testAWriteAfterADraftThatScrollsOutGetsNoBodyAndNoEnter() async throws {
    let delivered = try await deliver(capture: "hidden-draft-w115x16", delivery: "hidden")
    assertScreenHeld(
      delivered.outcome, "This session's input box was not empty when Corc pasted.", reading: "ours", before: "notEmpty")
    XCTAssertEqual(delivered.writes.count, 1)
    XCTAssertFalse(delivered.writes.contains(enterKey))
  }

  /// ⟲ review-paste S4: the look is never newer than the signals. A permission prompt's hook line lands in
  /// the spool while the screen — still showing the write — is being read for the CR's decision. The drain
  /// comes after the look, so the guard sees the prompt: no CR into the dialog.
  func testADialogThatOpensDuringTheLookGetsNoEnter() async throws {
    let delivered = try await deliver(dialogDuringTheLastLook: true)
    guard case .uncertain(let reason, enterSent: false, _) = delivered.outcome else { return XCTFail("\(delivered.outcome)") }
    XCTAssertEqual(reason, "A permission prompt shows in this session.")
    XCTAssertEqual(delivered.writes.count, 2)
    XCTAssertFalse(delivered.writes.contains(enterKey))
  }

  /// ⟲ b6 scope ruling, CX8e: the rotation's handoff request as `RotationRequest` writes it, in a 2x2 cell, where
  /// Claude's box shows only its last 5 rows. It is read from the output, as on main: one paste, one CR, recorded.
  /// The captures hold an older text, so the paste's answer is drawn from today's words: a tail that pushes the last
  /// nonce above those rows goes RED here.
  func testTheRotationsRequestStillGoesInInA2x2Cell() async throws {
    let nonce = "0f1e2d3c4b5a6978"
    let text = LegacyWords.request(nonce: nonce)
    let request = AutomationWrite(kind: .handoffRequest, injection: PromptInjection(line: try PromptLine.replaying(text, marker: nonce).get()))
    for (capture, columns) in [("rotation-w58x20", 58), ("rotation-w80x20", 80)] {
      let echo = ClaudePasteEchoFixture.cappedBoxBytes(text, columns: columns, box: 5)
      let delivered = try await deliver(capture: capture, delivery: "req", oneLine: request, echo: echo)
      guard case .recorded = delivered.outcome else { return XCTFail("\(capture): \(delivered.outcome)") }
      XCTAssertEqual(delivered.writes.count, 2, capture)
      XCTAssertEqual(delivered.writes.last, enterKey, capture)
    }
  }

  // MARK: review-paste's holes, end to end (on 6827922b each of these wrote the CR)

  /// ⟲ MUST-1: the leftover of an earlier withheld delivery in a 2x2 cell, then the next automatic
  /// delivery. The line is pasted, the screen shows only its tail, and nothing more goes in: no body, no
  /// CR.
  func testALeftoverInA2x2CellGetsNoBodyAndNoEnter() async throws {
    let delivered = try await deliver(capture: "leftover-w58x20", delivery: "new")
    assertScreenHeld(delivered.outcome, "Corc couldn't see all it pasted: this session's pane is under 58 columns or under 24 rows.", reading: "notWhole", before: "notEmpty")
    XCTAssertEqual(delivered.writes.count, 1)
    XCTAssertFalse(delivered.writes.contains(enterKey))
  }

  /// ⟲ S-a: the owner's text on the row under the caret. No body, no CR.
  func testTheOwnersTextUnderTheWriteGetsNoBodyAndNoEnter() async throws {
    let delivered = try await deliver(capture: "box-cases-w80x40", delivery: "below")
    assertScreenHeld(
      delivered.outcome, "This session's input box holds more than Corc pasted.", reading: "notOnlyOurs", before: "notEmpty")
    XCTAssertEqual(delivered.writes.count, 1)
    XCTAssertFalse(delivered.writes.contains(enterKey))
  }

  /// ⟲ S-b: a draft whose last row is one mark ("- "). No body, no CR.
  func testAWriteAfterAMarkTheOwnerTypedGetsNoBodyAndNoEnter() async throws {
    let delivered = try await deliver(capture: "box-cases-w80x40", delivery: "bullet")
    assertScreenHeld(
      delivered.outcome, "This session's input box holds more than Corc pasted.", reading: "notOnlyOurs", before: "notEmpty")
    XCTAssertEqual(delivered.writes.count, 1)
    XCTAssertFalse(delivered.writes.contains(enterKey))
  }

  /// ⟲ S-c: shell mode. The line is pasted after "!"; no body and no CR follow — for Deliver Now too.
  func testAWriteInShellModeGetsNoBodyAndNoEnter() async throws {
    for kind in [WriteKind.message, .deliverNow] {
      let delivered = try await deliver(capture: "box-cases-w80x40", delivery: "bang", kind: kind)
      assertScreenHeld(
        delivered.outcome, "This session's input box is not at its plain prompt.", reading: "otherMode", before: "notEmpty")
      XCTAssertEqual(delivered.writes.count, 1, "\(kind)")
      XCTAssertFalse(delivered.writes.contains(enterKey), "\(kind)")
    }
  }

  /// Deliver Now over the owner's draft (headed-1107e F2.6): the first paste starts with a line break, inside the
  /// same bracketed paste, so the message begins on its own line. Still ONE prompt: the only Enter is the last write.
  func testDeliverNowOverADraftStartsTheMessageOnItsOwnLine() async throws {
    let write = try ClaudePasteEchoFixture.write(kind: .deliverNow)
    let withBreak = PromptInjection.pasteStart + Data("\n".utf8) + Data(write.injection.line.text.utf8) + PromptInjection.pasteEnd
    let delivered = try await deliver(capture: "draft-w56x40", kind: .deliverNow)
    XCTAssertEqual(delivered.writes.first, withBreak)
    XCTAssertEqual(delivered.writes.filter { $0 == enterKey }.count, 1, "one prompt: no early Enter")
    XCTAssertEqual(delivered.writes.last, enterKey)
    XCTAssertFalse(delivered.writes.dropLast().contains(enterKey))
  }

  /// With no draft nothing changes: the line's paste is byte-identical to the plain one, no leading break.
  func testDeliverNowWithNoDraftWritesTheLineExactlyAsBefore() async throws {
    let write = try ClaudePasteEchoFixture.write(kind: .deliverNow)
    let delivered = try await deliver(kind: .deliverNow)
    XCTAssertEqual(delivered.writes.first, write.injection.lineWrite)
    XCTAssertFalse(String(decoding: delivered.writes[0], as: UTF8.self).contains("\n"))
  }

  /// The break is for Deliver Now only: a plain message never types over a draft, and its bytes stay as they were.
  func testAPlainMessageNeverGetsTheBreak() async throws {
    let write = try ClaudePasteEchoFixture.write(kind: .message)
    let delivered = try await deliver(kind: .message)
    XCTAssertEqual(delivered.writes.first, write.injection.lineWrite)
  }

}

private struct NoWriteAhead: AutomationWriteAhead {
  func typing(_ write: AutomationWrite) async throws {}
  func finished(_ write: AutomationWrite, outcome: AutomationWriteOutcome) async {}
}
