import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// CX5, A1's one exception, A2, A3, D2: the limit's own "continue" passes a Codex usage limit's hold only with its clearance, once due, on a captured limit screen, and every other
/// rule of the verdict stands. Rotation's Continue and every other write still hold (A3). And D3: the reset comes only from the failing turn's own token count, or nothing is typed.
final class CodexLimitContinueTests: XCTestCase {
  private static let reset = Clock.at(1_000)
  private static let due = reset.addingTimeInterval(60)
  private static let hit = UsageLimitHit(subscription: .codexPersonal, window: .weekly, resetsAt: reset, observedAt: Clock.at(4))

  private func screen(_ name: String) throws -> PaneScreen {
    try CodexScreenFixture.screen(name, in: CodexLimitShapesTests.path)
  }

  /// A Codex pane whose turn failed on the limit at 4 s.
  private func limited(_ hit: UsageLimitHit = hit, subscription: Subscription = .codexPersonal) -> AgentInputStateMachine {
    AgentInputStateMachine(subscription: subscription, generation: 1).applying([
      signal(.promptRecorded(markers: []), at: 1), signal(.turnEnded(TurnEnd()), at: 2), signal(.turnStarted(), at: 3),
      signal(.turnFailed(TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(hit))), at: 4),
    ])
  }

  private var quietTerminal: TerminalModeTracker {
    TerminalModeTracker().feeding(Data("\u{1B}[?2004h".utf8), at: Clock.at(0))
  }

  private func context(
    clearance: LimitContinueClearance? = LimitContinueClearance(due: due, resume: .continueLine), reading: CodexScreenReading = .mainConversation,
    limitScreen: CodexLimitScreenReading = .limitShown(isBoxIdle: true), gate: WriteGate = .allowed
  ) -> VerdictContext {
    VerdictContext(
      writeGate: gate, terminal: quietTerminal, codexScreen: reading, limitContinue: clearance, codexLimitScreen: limitScreen)
  }

  private func holds(
    _ machine: AgentInputStateMachine, kind: WriteKind = .limitContinue, at time: Date = due, checkpoint: VerdictCheckpoint = .beforePaste, _ context: VerdictContext
  ) -> [InjectionHold] {
    machine.injectionVerdict(for: kind, checkpoint: checkpoint, now: time, context: context).holds
  }

  private func isLimitHold(_ hold: InjectionHold) -> Bool {
    if case .limitBlocked = hold { return true }
    return false
  }

  // MARK: The exception

  /// ⟲ With the clearance, due, on a captured limit screen with an empty box: allowed.
  func testTheLimitContinuePassesWhenDue() {
    XCTAssertEqual(holds(limited(), context()), [])
    XCTAssertEqual(holds(limited(), at: Self.due.addingTimeInterval(3_600), context()), [])
  }

  /// #86 I10: use both readers on the same captured frame, as MonitorInjectionPane does. The
  /// 30-column plain limit really has the whole idle placeholder and admits beforePaste; a short
  /// 80x14 pane also does. At 60x10 the limit sentence has scrolled off, so no byte is admitted.
  func testCapturedPlainLimitGeometryAtBeforePaste() throws {
    for (name, title) in [("w-weekly-30x40", nil), ("w-weekly-80x14", "Limit widths"), ("c-continue-due", "Limit continue")] {
      let shown = try screen(name)
      let main = CodexScreenReader.read(shown, hasHadSubAgent: false, threadName: title)
      let limit = CodexLimitShapes.read(shown)
      XCTAssertEqual(main, .mainConversation, name)
      XCTAssertEqual(limit, .limitShown(isBoxIdle: true), name)
      XCTAssertEqual(holds(limited(), context(reading: main, limitScreen: limit)), [], name)
    }
    let tooShort = try screen("w-weekly-60x10")
    let limit = CodexLimitShapes.read(tooShort)
    XCTAssertEqual(limit, .notCaptured)
    XCTAssertTrue(holds(limited(), context(
      reading: CodexScreenReader.read(tooShort, hasHadSubAgent: false, threadName: "Limit widths"), limitScreen: limit
    )).contains(.limitScreenNotCaptured))
  }

  /// ⟲ A13, mutant: never before the reset plus its jitter, by one second: the clearance's due, and the reset the CLI named if a clearance comes early.
  func testTheLimitContinueHoldsBeforeTheResetPlusItsJitter() {
    XCTAssertTrue(holds(limited(), at: Self.due.addingTimeInterval(-1), context()).contains(where: isLimitHold))
    let early = context(clearance: LimitContinueClearance(due: Self.reset.addingTimeInterval(-1), resume: .continueLine))
    XCTAssertTrue(holds(limited(), at: Self.due, early).contains(where: isLimitHold), "a clearance earlier than the reset the CLI named")
  }

  /// ⟲ D1: with the switch off the write has no clearance: it holds, as every write at a limit.
  func testNoClearanceHolds() {
    XCTAssertTrue(holds(limited(), context(clearance: nil)).contains(where: isLimitHold))
  }

  /// ⟲ A3, A13, mutant: after the reset, rotation's Continue into a limit-blocked pane still holds, clearance or not. And every other write.
  func testEveryOtherWriteStillHoldsAtTheLimit() {
    for kind in WriteKind.allCases where kind != .limitContinue {
      XCTAssertTrue(holds(limited(), kind: kind, context()).contains(where: isLimitHold), "\(kind)")
    }
  }

  /// ⟲ D4, A13, mutant: an unknown screen is never read as a limit, and no "cannot tell" path types. I3: the hold says what it is, in words that don't contradict the banner's.
  func testAnUncapturedScreenHoldsTheContinue() {
    XCTAssertEqual(holds(limited(), context(limitScreen: .notCaptured)), [.limitScreenNotCaptured])
    let noReading = VerdictContext(writeGate: .allowed, terminal: quietTerminal, codexScreen: .mainConversation, limitContinue: LimitContinueClearance(due: Self.due, resume: .continueLine))
    XCTAssertEqual(holds(limited(), noReading), [.limitScreenNotCaptured], "no reading at all")
    XCTAssertEqual(InjectionHold.limitScreenNotCaptured.text, "Corc can't recognize this session's screen.")
    XCTAssertTrue(holds(limited(), at: Self.due.addingTimeInterval(-1), context(limitScreen: .notCaptured)).contains(where: isLimitHold), "not due: the limit's own")
  }

  /// ⟲ Before the first byte the box must be empty; after it, the box holds this write.
  func testABoxWithTextHoldsBeforeTheFirstByteOnly() {
    let withText = context(limitScreen: .limitShown(isBoxIdle: false))
    XCTAssertEqual(holds(limited(), checkpoint: .beforePaste, withText), [.limitBoxHasText])
    XCTAssertEqual(holds(limited(), checkpoint: .beforeBody, withText), [])
    XCTAssertEqual(holds(limited(), checkpoint: .beforeEnter, withText), [])
    XCTAssertEqual(InjectionHold.limitBoxHasText.text, "This session's input box has text in it.")
  }

  /// ⟲ F2: only a reset the CLI itself reported, after the hit. The machine's hit holds what the CLI said, and usage's time never gets here: with no reset, or an old one, the
  /// clearance opens nothing, however due it says it is.
  func testALimitContinueHoldsWithNoResetFromTheCLI() {
    for (name, reset) in [("no reset", nil), ("a reset before the hit", Clock.at(3)), ("a reset at the hit", Clock.at(4))] as [(String, Date?)] {
      let machine = limited(UsageLimitHit(subscription: .codexPersonal, window: .weekly, resetsAt: reset, observedAt: Clock.at(4)))
      XCTAssertTrue(holds(machine, context()).contains(where: isLimitHold), name)
      XCTAssertTrue(holds(machine, at: Self.due.addingTimeInterval(86_400), context()).contains(where: isLimitHold), name)
    }
  }

  /// ⟲ I2: a limit's "continue" with no usage limit standing holds, on either provider: no limit, nothing to continue from.
  func testALimitContinueWithNoLimitHolds() {
    let idle = AgentInputStateMachine(subscription: .codexPersonal, generation: 1).applying([
      signal(.promptRecorded(markers: []), at: 1), signal(.turnEnded(TurnEnd()), at: 2),
    ])
    XCTAssertEqual(holds(idle, at: Clock.at(1_000), context(clearance: nil)), [.noUsageLimit])
    XCTAssertEqual(holds(idle, at: Clock.at(1_000), context()), [.noUsageLimit], "a clearance opens nothing here")
    XCTAssertEqual(holds(idle, kind: .message, at: Clock.at(1_000), context(clearance: nil)), [], "another write passes: the hold is this kind's alone")
    XCTAssertEqual(InjectionHold.noUsageLimit.text, "This session isn't at a usage limit.")
  }

  /// ⟲ A13, mutant: an overlay during the wait holds, each kind; so does a sub-agent's view and a screen Corc can't read. The limit's own reading is no way past rule 7.
  func testAnOverlayHoldsTheContinue() {
    for kind in CodexApprovalKind.allCases {
      XCTAssertEqual(holds(limited(), context(reading: .approval(kind))), [kind.hold], "\(kind)")
    }
    XCTAssertEqual(holds(limited(), context(reading: .subAgent(label: nil))), [.codexSubAgentShown])
    XCTAssertEqual(holds(limited(), context(reading: .cannotTell(.inputBoxHidden))), [.codexScreenUnclear(.inputBoxHidden)])
  }

  /// ⟲ A key since the last prompt holds: the owner is at this pane. It holds whatever the clearance says, and Esc is a key.
  func testAKeyHoldsTheContinue() {
    let typed = limited().recordingUserInput(at: Clock.at(10), isSubmitKey: false)
    XCTAssertFalse(holds(typed, context()).isEmpty)
    XCTAssertFalse(holds(typed, context()).contains(where: isLimitHold), "the clearance took only the limit's hold")
  }

  /// ⟲ Rule 1, the live kill switch: writes off holds the continue with the rest.
  func testWritesOffHoldTheContinue() {
    let off = context(gate: .paused(.providerWritesOff(.codex)))
    XCTAssertEqual(holds(limited(), off), [.writesPaused(.providerWritesOff(.codex))])
  }

  /// ⟲ D7, A1: a Claude pane is never typed into at a limit: its limit screen can put a paid option under Enter. No clearance can say otherwise.
  func testAClaudePaneNeverPasses() {
    let claude = UsageLimitHit(subscription: .claudePersonal, window: .fiveHour, resetsAt: Self.reset, observedAt: Clock.at(4))
    let machine = AgentInputStateMachine(subscription: .claudePersonal, generation: 1).applying([
      signal(.sessionStarted(.startup), at: 0), signal(.promptSubmitted(promptID: "p", markers: []), at: 1),
      signal(.turnFailed(TurnFailure(error: "rate_limit", kind: .usageLimit(claude))), at: 4),
    ])
    XCTAssertTrue(holds(machine, context()).contains(where: isLimitHold))
  }

  /// ⟲ Only a usage limit's block: a full context, or any other failed turn, holds.
  func testOtherFailedTurnsNeverPass() {
    let other = AgentInputStateMachine(subscription: .codexPersonal, generation: 1).applying([
      signal(.turnStarted(), at: 3), signal(.turnFailed(TurnFailure(error: "other", kind: .other)), at: 4),
    ])
    XCTAssertEqual(holds(other, context()), [.turnFailed(error: "other")])
  }

  // MARK: D3: the reset, from the failing turn's own token count

  private var folders: [TempFolder] = []

  override func tearDown() {
    folders.forEach { $0.remove() }
    folders = []
    super.tearDown()
  }

  /// The records as the App follows a rollout.
  private func pane(_ lines: [String]) throws -> AgentPaneSignals {
    let folder = try TempFolder()
    folders.append(folder)
    try folder.write("signals.jsonl", "")
    try folder.write("rollout.jsonl", lines.joined(separator: "\n") + "\n")
    return AgentPaneSignals(
      .init(
        agent: testAgent, generation: 1, subscription: .codexPersonal, spoolPath: folder.path("signals.jsonl"), launchedAt: Clock.at(0), launchVersion: "0.164.0",
        expectsStatusLine: false)
    )
    .followingCLIFile(folder.path("rollout.jsonl")) { _ in Clock.at(0) }
    .withHistoryScanned()
    .draining(now: Clock.at(100)).signals
  }

  private func stamp(_ seconds: TimeInterval) -> String {
    Clock.at(seconds).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
  }

  private func record(_ seconds: TimeInterval, _ type: String, _ payload: String) -> String {
    #"{"timestamp":"\#(stamp(seconds))","type":"\#(type)","payload":\#(payload)}"#
  }

  private func started(_ seconds: TimeInterval) -> String {
    record(seconds, "event_msg", #"{"type":"task_started","turn_id":"t\#(Int(seconds))","model_context_window":258400}"#)
  }

  private func ended(_ seconds: TimeInterval) -> String {
    record(seconds, "event_msg", #"{"type":"task_complete","turn_id":"t\#(Int(seconds))","last_agent_message":"ok"}"#)
  }

  private func limitFailure(_ seconds: TimeInterval) -> String {
    record(seconds, "event_msg", #"{"type":"task_complete","turn_id":"t","last_agent_message":null,"error":{"message":"You’ve hit your usage limit.","codex_error_info":"usage_limit_exceeded"}}"#)
  }

  private func count(_ seconds: TimeInterval, primary: String?, secondary: String? = nil) -> String {
    #"""
    {"timestamp":"\#(stamp(seconds))","type":"event_msg","payload":{"type":"token_count","info":null,"rate_limits":{"limit_id":"codex","primary":\#(primary ?? "null"),"secondary":\#(secondary ?? "null"),"plan_type":null,"rate_limit_reached_type":null}}}
    """#
  }

  private func window(_ used: Double, minutes: Int = 10_080, resets: TimeInterval?) -> String {
    let reset = resets.map { "\(Int(Clock.at($0).timeIntervalSince1970))" } ?? "null"
    return #"{"used_percent":\#(used),"window_minutes":\#(minutes),"resets_at":\#(reset)}"#
  }

  private func blockedHit(_ pane: AgentPaneSignals, line: UInt = #line) -> UsageLimitHit? {
    guard case .limitBlocked(let hit) = pane.machine.state else {
      XCTFail("\(pane.machine.state)", line: line)
      return nil
    }
    return hit
  }

  /// ⟲ D3: the reset and the window come from the token count just before the failed turn's record.
  func testTheResetComesFromTheFailingTurnsTokenCount() throws {
    let lines = [started(1), count(2, primary: window(100, resets: 5_000)), limitFailure(3)]
    let hit = blockedHit(try pane(lines))
    XCTAssertEqual(hit?.resetsAt, Clock.at(5_000))
    XCTAssertEqual(hit?.window, .weekly)
  }

  /// ⟲ A13, mutant: no token count, a full window with no reset, none full: the reset is unknown, fail closed. An older turn's count says nothing of this one, nor a later count
  /// that takes the full window back.
  func testNoTokenCountMeansNoReset() throws {
    let cases: [(String, [String])] = [
      ("no count at all", [started(1), limitFailure(3)]),
      ("a full window with no reset", [started(1), count(2, primary: window(100, resets: nil)), limitFailure(3)]),
      ("no window full", [started(1), count(2, primary: window(99.5, resets: 5_000)), limitFailure(3)]),
      ("no windows", [started(1), count(2, primary: nil), limitFailure(3)]),
      ("an older turn's count", [started(1), count(2, primary: window(100, resets: 5_000)), ended(2.5), started(3), limitFailure(4)]),
      ("a later count takes it back", [started(1), count(2, primary: window(100, resets: 5_000)), count(2.5, primary: window(40, resets: 5_000)), limitFailure(3)]),
    ]
    for (name, lines) in cases {
      let hit = blockedHit(try pane(lines))
      XCTAssertNil(hit?.resetsAt, name)
    }
  }

  /// ⟲ An older turn's count never reaches a later turn's limit, each way it could: a turn's end clears it with no start seen after, and a turn's start clears it with no end seen before.
  func testAnOlderTurnsCountNeverReachesALaterTurnsLimit() throws {
    let aborted = record(2.5, "event_msg", #"{"type":"turn_aborted","turn_id":"t1","reason":"interrupted"}"#)
    let cases: [(String, [String])] = [
      ("its clean end, and no start seen after it", [started(1), count(2, primary: window(100, resets: 5_000)), ended(2.5), limitFailure(4)]),
      ("its abort, and no start seen after it", [started(1), count(2, primary: window(100, resets: 5_000)), aborted, limitFailure(4)]),
      ("no end seen, and the next turn's start", [started(1), count(2, primary: window(100, resets: 5_000)), started(3), limitFailure(4)]),
    ]
    for (name, lines) in cases {
      XCTAssertNil(blockedHit(try pane(lines))?.resetsAt, name)
    }
    // A failed turn's own count goes with it too: the next failure has none.
    let two = [started(1), count(2, primary: window(100, resets: 5_000)), limitFailure(3), limitFailure(4)]
    XCTAssertEqual(blockedHit(try pane(two))?.resetsAt, Clock.at(5_000), "the block keeps what the first said")
  }

  /// ⟲ Both windows full: the one that opens last, or the "continue" fails on the other. One of them with no reset: not known.
  func testBothWindowsFullTakeTheLaterReset() throws {
    let both = [started(1), count(2, primary: window(100, minutes: 300, resets: 2_000), secondary: window(100, resets: 9_000)), limitFailure(3)]
    let hit = blockedHit(try pane(both))
    XCTAssertEqual(hit?.resetsAt, Clock.at(9_000))
    XCTAssertEqual(hit?.window, .weekly)
    let oneUnknown = [started(1), count(2, primary: window(100, minutes: 300, resets: 2_000), secondary: window(100, resets: nil)), limitFailure(3)]
    XCTAssertNil(blockedHit(try pane(oneUnknown))?.resetsAt)
  }

  /// ⟲ `error.resets_at`, if a later Codex writes one, wins over the count.
  func testTheRecordsOwnResetWins() throws {
    let failure = record(3, "event_msg", #"{"type":"task_complete","turn_id":"t","error":{"message":"m","codex_error_info":{"usage_limit_exceeded":{"resets_at":\#(Int(Clock.at(7_000).timeIntervalSince1970))}}}}"#)
    let hit = blockedHit(try pane([started(1), count(2, primary: window(100, resets: 5_000)), failure]))
    XCTAssertEqual(hit?.resetsAt, Clock.at(7_000))
  }

  // MARK: The capture

  private func recordsOf(_ session: String, turns: Set<String>? = nil) throws -> [String] {
    try Fixture.lines("codex/cx5-0164-limit-records.jsonl").compactMap { raw -> String? in
      let fields = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any]
      guard fields?["session"] as? String == session, let turn = fields?["turn"] as? String, turns?.contains(turn) ?? true else { return nil }
      return String(decoding: raw, as: UTF8.self)
    }
  }

  /// ⟲ The capture, whole: the real TUI's records at a limit (this account's window: weekly, primary, no secondary) and its screen at the due time. Before the due time holds; at it, passes;
  /// with the box drawn again after the paste, passes the later checks. Corc's own record goes on: rotation's Continue holds on the very same state.
  func testTheCapturedLimitPassesOnlyWhenDue() throws {
    let signals = try pane(try recordsOf("C", turns: ["launch", "L0", "L1"]))
    let hit = try XCTUnwrap(blockedHit(signals))
    XCTAssertEqual(hit.window, .weekly)
    let reset = try XCTUnwrap(hit.resetsAt, "D3: from the token count before the record")
    let due = reset.addingTimeInterval(60)
    let clearance = LimitContinueClearance(due: due, resume: .continueLine)
    let machine = signals.machine
    let idle = try screen("c-continue-due")
    func verdict(_ kind: WriteKind, at time: Date, checkpoint: VerdictCheckpoint = .beforePaste, on shown: PaneScreen) -> [InjectionHold] {
      let context = VerdictContext(
        writeGate: .allowed, terminal: quietTerminal, codexScreen: CodexScreenReader.read(shown, hasHadSubAgent: false, threadName: "Limit continue"), limitContinue: clearance,
        codexLimitScreen: CodexLimitShapes.read(shown))
      return machine.injectionVerdict(for: kind, checkpoint: checkpoint, now: time, context: context).holds
    }
    XCTAssertEqual(verdict(.limitContinue, at: due, on: idle), [])
    XCTAssertTrue(verdict(.limitContinue, at: due.addingTimeInterval(-1), on: idle).contains(where: isLimitHold))
    XCTAssertTrue(verdict(.continuePrompt, at: due, on: idle).contains(where: isLimitHold))
    XCTAssertEqual(verdict(.limitContinue, at: due, checkpoint: .beforeEnter, on: try screen("c-continue-pasted")), [])
    XCTAssertEqual(verdict(.limitContinue, at: due, checkpoint: .beforePaste, on: try screen("c-continue-pasted")), [.limitBoxHasText], "the box isn't empty")
  }

  /// ⟲ F5: what the recorder keeps is enough: the capture's limit, read from its saved lines alone, is the same limit (D4: a real hit's file goes in as a fixture).
  func testTheSavedLinesReadBackAsTheSameLimit() throws {
    let records = try recordsOf("C", turns: ["launch", "L0", "L1"])
    let hit = try XCTUnwrap(blockedHit(try pane(records)))
    let saved = records.compactMap { CodexRolloutRecordParser.limitLine(Data($0.utf8)) }
    XCTAssertGreaterThanOrEqual(saved.count, 3, "two token counts and the failed turn")
    let back = try XCTUnwrap(blockedHit(try pane(saved)))
    XCTAssertEqual(back.window, hit.window)
    XCTAssertEqual(back.resetsAt, hit.resetsAt)
    XCTAssertNotNil(back.resetsAt)
  }

  /// ⟲ The goal's capture: the records read the same limit. Its screen takes `/goal resume`, and holds the plain line: that would leave the goal paused.
  func testAGoalAtItsLimitTakesOnlyItsResume() throws {
    let signals = try pane(try recordsOf("G", turns: ["launch", "G1"]))
    let hit = try XCTUnwrap(blockedHit(signals))
    let due = try XCTUnwrap(hit.resetsAt).addingTimeInterval(60)
    let shown = try screen("g-goal-past-reset")
    func holds(_ resume: LimitResume, on shown: PaneScreen) -> [InjectionHold] {
      let context = VerdictContext(
        writeGate: .allowed, terminal: quietTerminal, codexScreen: CodexScreenReader.read(shown, hasHadSubAgent: false, threadName: nil),
        limitContinue: LimitContinueClearance(due: due, resume: resume), codexLimitScreen: CodexLimitShapes.read(shown))
      return signals.machine.injectionVerdict(for: .limitContinue, now: due, context: context).holds
    }
    XCTAssertEqual(holds(.goalResume, on: shown), [])
    XCTAssertEqual(holds(.continueLine, on: shown), [.limitScreenChanged])
    XCTAssertEqual(holds(.goalResume, on: try screen("gp-goal-paused")), [.limitGoalPausedByOwner], "a goal the owner paused")
    XCTAssertEqual(holds(.continueLine, on: try screen("gp-goal-paused")), [.limitGoalPausedByOwner], "a goal the owner paused")
  }

  /// ⟲ What goes in is what the screen asks for, or nothing, at every look: the verdict holds the clearance's text to the screen. A screen that changed since the pre-flight holds.
  func testEachScreenTakesOnlyItsOwnWrite() {
    func context(_ resume: LimitResume, _ reading: CodexLimitScreenReading) -> VerdictContext {
      self.context(clearance: LimitContinueClearance(due: Self.due, resume: resume), limitScreen: reading)
    }
    XCTAssertEqual(holds(limited(), context(.goalResume, .goalLimitShown(isBoxIdle: true))), [])
    XCTAssertEqual(holds(limited(), context(.continueLine, .limitShown(isBoxIdle: true))), [])
    XCTAssertEqual(holds(limited(), context(.continueLine, .goalLimitShown(isBoxIdle: true))), [.limitScreenChanged], "the line on the goal's screen")
    XCTAssertEqual(holds(limited(), context(.goalResume, .limitShown(isBoxIdle: true))), [.limitScreenChanged], "the command on a plain screen")
    XCTAssertEqual(holds(limited(), context(.goalResume, .notCaptured)), [.limitScreenNotCaptured])
    for checkpoint in [VerdictCheckpoint.beforeBody, .beforeEnter] {
      XCTAssertEqual(holds(limited(), checkpoint: checkpoint, context(.goalResume, .goalLimitShown(isBoxIdle: false))), [], "\(checkpoint): the box holds this write")
      XCTAssertEqual(holds(limited(), checkpoint: checkpoint, context(.goalResume, .limitShown(isBoxIdle: false))), [.limitScreenChanged], "\(checkpoint)")
      XCTAssertEqual(holds(limited(), checkpoint: checkpoint, context(.continueLine, .goalLimitShown(isBoxIdle: false))), [.limitScreenChanged], "\(checkpoint)")
    }
    XCTAssertEqual(InjectionHold.limitScreenChanged.text, "This session's screen changed since Corc looked, so Corc looks again.")
  }

  /// ⟲ Everything else is shared with the plain line: an empty box before the first byte, the CLI's own reset only, the reset plus its jitter, the overlay's hold, a key's.
  func testAGoalResumeSharesThePlainWritesRules() {
    let goal = LimitContinueClearance(due: Self.due, resume: .goalResume)
    func context(_ reading: CodexLimitScreenReading = .goalLimitShown(isBoxIdle: true), screen: CodexScreenReading = .mainConversation) -> VerdictContext {
      self.context(clearance: goal, reading: screen, limitScreen: reading)
    }
    XCTAssertEqual(holds(limited(), context(.goalLimitShown(isBoxIdle: false))), [.limitBoxHasText])
    XCTAssertTrue(holds(limited(), at: Self.due.addingTimeInterval(-1), context()).contains(where: isLimitHold), "before the reset plus its jitter")
    let noReset = limited(UsageLimitHit(subscription: .codexPersonal, window: .weekly, resetsAt: nil, observedAt: Clock.at(4)))
    XCTAssertTrue(holds(noReset, context()).contains(where: isLimitHold), "no reset of the CLI's")
    XCTAssertEqual(holds(limited(), context(screen: .approval(.exec))), [CodexApprovalKind.exec.hold])
    XCTAssertFalse(holds(limited().recordingUserInput(at: Clock.at(10), isSubmitKey: false), context()).isEmpty, "a key")
    XCTAssertTrue(holds(limited(), kind: .continuePrompt, context()).contains(where: isLimitHold), "rotation's Continue, with the goal's clearance")
  }

  // MARK: The write and its record

  /// ⟲ The write's bytes come from its clearance. `/goal resume`, a bracketed paste, marker or no marker; the plain line with its nonce. No other text gets past the line rules: only this one value.
  func testTheWritesTextIsItsClearances() throws {
    let goal = try XCTUnwrap(AutomationWrite.limitContinue(LimitContinueClearance(due: Self.due, resume: .goalResume), nonce: "0123456789abcdef"))
    XCTAssertEqual(goal.kind, .limitContinue)
    XCTAssertEqual(goal.injection.line, .goalResume)
    XCTAssertEqual(goal.injection.lineWrite, PromptInjection.pasteStart + Data("/goal resume".utf8) + PromptInjection.pasteEnd)
    XCTAssertEqual(goal.limitContinue?.resume, .goalResume)
    let plain = try XCTUnwrap(AutomationWrite.limitContinue(LimitContinueClearance(due: Self.due, resume: .continueLine), nonce: "0123456789abcdef"))
    XCTAssertEqual(plain.injection.line.text, "Corc resume 0123456789abcdef: your usage limit has reset. Continue with the task you were working on.")
    XCTAssertEqual(plain.injection.recordMarkers, ["0123456789abcdef"])
    XCTAssertEqual(plain.limitContinue?.resume, .continueLine)
    guard case .failure = PromptLine.request("CommandOS /goal resume 0123456789abcdef", marker: "0123456789abcdef") else { return XCTFail("a slash word got past the line rules") }
    guard case .failure = PromptLine.request("/goal resume", marker: "0123456789abcdef") else { return XCTFail("a slash command got past the line rules") }
    XCTAssertEqual(LimitResume.goalResume.typedWords, "/goal resume")
    XCTAssertEqual(LimitResume.continueLine.typedWords, "continue")
  }

  /// ⟲ N6: a failed turn's signal carries its message: the `.other` look reads it.
  func testAFailedTurnsSignalCarriesItsMessage() throws {
    let line = record(3, "event_msg", #"{"type":"task_complete","turn_id":"t","error":{"message":"You hit a rate limit.","codex_error_info":"other"}}"#)
    let parsed = CodexRolloutRecordParser.parse(line: Data(line.utf8))
    guard case .turnFailed(let failure)? = parsed.signal(generation: 1, subscription: .codexPersonal, receivedAt: Clock.at(4))?.kind else { return XCTFail("\(parsed)") }
    XCTAssertEqual(failure.error, "other")
    XCTAssertEqual(failure.kind, .other)
    XCTAssertEqual(failure.message, "You hit a rate limit.")
  }

  /// ⟲ A goal resume's record is Codex's own `user.goal` item (r08): at or after the watch's start. A prompt doesn't answer it, and a goal command doesn't answer a prompt's watch.
  func testAGoalCommandIsTheRecordOfAGoalResumeAlone() throws {
    let userGoal = record(10, "response_item", #"{"type":"message","role":"user","content":[{"type":"input_text","text":"<codex_internal_context source=\"user_goal\">x"}],"internal_chat_message_metadata_passthrough":{"content_item_kinds":["user.goal"]}}"#)
    let prompt = record(10, "response_item", #"{"type":"message","role":"user","content":[{"type":"input_text","text":"a typed prompt"}],"internal_chat_message_metadata_passthrough":{"content_item_kinds":["user.text"]}}"#)
    func recorded(_ line: String, markers: [String], since: TimeInterval) throws -> Date? {
      let folder = try TempFolder()
      folders.append(folder)
      try folder.write("signals.jsonl", "")
      try folder.write("rollout.jsonl", "")
      let id = UUID()
      let watched = AgentPaneSignals(
        .init(
          agent: testAgent, generation: 1, subscription: .codexPersonal, spoolPath: folder.path("signals.jsonl"), launchedAt: Clock.at(0), launchVersion: "0.164.0",
          expectsStatusLine: false)
      )
      .followingCLIFile(folder.path("rollout.jsonl")) { _ in Clock.at(0) }
    .withHistoryScanned()
      .draining(now: Clock.at(1)).signals
      .watchingRecord(id, markers: markers, since: Clock.at(since))
      try folder.write("rollout.jsonl", line + "\n")
      return watched.draining(now: Clock.at(100)).signals.recordedAt(id)
    }
    let goalMarkers = PromptInjection(line: .goalResume).recordMarkers
    XCTAssertEqual(try recorded(userGoal, markers: goalMarkers, since: 5), Clock.at(10))
    XCTAssertNil(try recorded(userGoal, markers: goalMarkers, since: 11), "older than the write")
    XCTAssertNil(try recorded(prompt, markers: goalMarkers, since: 5), "a prompt is no goal command")
    XCTAssertNil(try recorded(userGoal, markers: ["0123456789abcdef"], since: 5), "a goal command answers no prompt's watch")
  }

  /// ⟲ The capture, whole (r08): the goal's limit, then Codex's own record of `/goal resume`, then the goal's own turn: `task_started` with its turn's own root.
  func testTheCapturesRecordsOfAGoalResume() throws {
    let toLimit = try pane(try recordsOf("R", turns: ["launch", "G1"]))
    XCTAssertNotNil(blockedHit(toLimit)?.resetsAt)
    let lines = try Fixture.lines("codex/cx5-0164-limit-records.jsonl").filter { raw in
      let fields = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any]
      return fields?["session"] as? String == "R" && fields?["turn"] as? String == "RC"
    }
    XCTAssertEqual(lines.count, 1)
    guard case .goalCommand = CodexRolloutRecordParser.parse(line: try XCTUnwrap(lines.first)).record else { return XCTFail("the resume's record") }
    let resumed = try pane(try recordsOf("R", turns: ["launch", "G1", "RC", "R1"]))
    XCTAssertNil(resumed.machine.block, "the resumed turn ended clean")
    let again = try pane(try recordsOf("R"))
    XCTAssertNotNil(blockedHit(again)?.resetsAt, "the goal's next turn hit the limit again")
    XCTAssertNotEqual(blockedHit(again)?.resetsAt, blockedHit(toLimit)?.resetsAt, "with its own reset")
  }

  /// ⟲ The capture with a sub-agent: an approval over the limit reads as itself, and holds, and after Esc the limit screen is back.
  func testASubAgentsOverlayDuringTheWaitHoldsAndGoes() throws {
    let overlay = try screen("o-overlay-exec")
    XCTAssertEqual(CodexScreenReader.read(overlay, hasHadSubAgent: true, threadName: nil), .approval(.exec))
    XCTAssertEqual(CodexLimitShapes.read(overlay), .notCaptured)
    let after = try screen("o-overlay-esc")
    XCTAssertEqual(CodexScreenReader.read(after, hasHadSubAgent: true, threadName: nil), .mainConversation)
    XCTAssertEqual(CodexLimitShapes.read(after), .limitShown(isBoxIdle: true))
  }
}
