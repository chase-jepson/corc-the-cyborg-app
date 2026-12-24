import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// cl5b, CT-176 (PQ-1, PQ-2): rule 4 — "output quiet 1.0 s before a paste" — reads a Claude lead's own rows. A lead at
/// its prompt whose teammates work keeps printing their ticker under its input box (V1o F1: a visible PTY read every
/// 1.000 s, the byte rule quiet 0.2 % of the time). The region rule reads it quiet once its lead rows stood 1 s, the
/// view drew every frame read, and its flow is known to sit at its bottom. It loosens rule 4's output term only: every
/// other hold stays, and every case it can't vouch for keeps the byte rule.
final class ClaudeRegionRuleTests: XCTestCase {
  private let session = UUID(uuidString: "00000000-0000-4000-8000-00000000c15b")!
  private var folders: [TempFolder] = []

  override func tearDown() {
    folders.forEach { $0.remove() }
    folders = []
    super.tearDown()
  }

  /// The teammates' ticker printed at 29.8 s: the byte rule reads the pane busy until 30.8 s. Its last frame is `read`.
  private func ticking(read: UInt64 = 30) -> TerminalModeTracker {
    TerminalModeTracker.readyForPaste(lastOutput: 4)
      .feeding(Data("29s · ↓ 67.6k tokens".utf8), at: Clock.at(29.8), sequence: read)
  }

  /// A lead region whose lead rows stood still since `since`, the view drawn through frame `drawn`, at its proven
  /// bottom unless `isAtBottom` is false.
  private func region(since: TimeInterval = 20, drawn: UInt64 = 30, isAtBottom: Bool = true) -> LeadRegionReading {
    LeadRegionReading(drawnThrough: drawn, quietSince: Clock.at(since), isAtBottom: isAtBottom)
  }

  private func holds(
    _ machine: AgentInputStateMachine = .claudeAtPrompt(), _ kind: WriteKind = .message, now: TimeInterval = 30,
    checkpoint: VerdictCheckpoint = .beforePaste, terminal: TerminalModeTracker? = nil,
    leadRegion: LeadRegionReading?, claudeView: ClaudeViewReading? = .main
  ) -> [InjectionHold] {
    let context = VerdictContext(
      writeGate: .allowed, terminal: terminal ?? ticking(), claudeView: claudeView, leadRegion: leadRegion,
      codexScreen: .mainConversation)
    return machine.injectionVerdict(for: kind, checkpoint: checkpoint, now: Clock.at(now), context: context).holds
  }

  // MARK: The loosening

  /// ⟲ PQ-1, PQ-2: the ticker keeps the byte rule busy; quiet lead rows at a proven bottom let every write kind in —
  /// a message, Deliver Now, the rotation's handoff request, Continue.
  func testQuietLeadRowsAtTheBottomLetEveryWriteIn() {
    XCTAssertEqual(holds(leadRegion: nil), [.recentOutput], "today: the ticker holds")
    for kind in WriteKind.withNoLimitStanding {
      XCTAssertEqual(holds(.claudeAtPrompt(), kind, leadRegion: region()), [], "\(kind)")
    }
  }

  /// ⟲ The lead rows must have stood a full second: a change 0.5 s ago holds.
  func testALeadRowChangeLessThanASecondAgoHolds() {
    XCTAssertEqual(holds(leadRegion: region(since: 29.5)), [.recentOutput])
    XCTAssertEqual(holds(leadRegion: region(since: 29)), [])
  }

  /// ⟲ review-cl5d M2: off a proven bottom the region rule says nothing.
  func testOffAProvenBottomTheByteRuleHolds() {
    XCTAssertEqual(holds(leadRegion: region(isAtBottom: false)), [.recentOutput])
  }

  /// ⟲ review-cl5d S2: a frame the monitor read that the view has not drawn may be lead output: the byte rule holds.
  func testAFrameReadAndNotDrawnHolds() {
    XCTAssertEqual(holds(terminal: ticking(read: 31), leadRegion: region(drawn: 30)), [.recentOutput])
    XCTAssertEqual(holds(terminal: ticking(read: 30), leadRegion: region(drawn: 31)), [])
  }

  /// ⟲ A look whose box it couldn't vouch for leaves no quiet time: the byte rule holds.
  func testNoQuietTimeHolds() {
    let unusable = LeadRegionReading(drawnThrough: 30, quietSince: nil, isAtBottom: true)
    XCTAssertEqual(holds(leadRegion: unusable), [.recentOutput])
  }

  /// ⟲ Codex keeps the byte rule (its screen layout is no part of this; providers-interchangeable keeps today's rule).
  func testCodexKeepsTheByteRule() {
    let codex = AgentInputStateMachine(subscription: .codexPersonal, generation: 1).applying([
      signal(.promptRecorded(markers: []), at: 1), signal(.turnStarted(turnID: "t1"), at: 1),
      signal(.turnEnded(TurnEnd(turnID: "t1", replyHead: "ok")), at: 5),
    ])
    XCTAssertTrue(holds(codex, leadRegion: region(), claudeView: nil).contains(.recentOutput))
  }

  /// ⟲ Only the check before the first byte reads rule 4: the later checks skip it as before, with or without a region.
  func testTheLaterChecksAreUnchanged() {
    for checkpoint in [VerdictCheckpoint.beforeBody, .beforeEnter] {
      XCTAssertEqual(holds(checkpoint: checkpoint, leadRegion: nil), [], "\(checkpoint)")
      XCTAssertEqual(holds(checkpoint: checkpoint, leadRegion: region(isAtBottom: false)), [], "\(checkpoint)")
    }
  }

  // MARK: Every other hold stays

  /// ⟲ V1o I80: at 80x24 no lead row changed for 1.33 s inside the lead's own Bash. That turn is hooked: the region
  /// rule reads it quiet, and the lifecycle hold still holds — the region rule never releases inside a turn the hooks
  /// know is running. The output term alone changes.
  func testTheRegionRuleNeverReleasesInsideAHookedTurn() {
    let working = AgentInputStateMachine.claudeAtPrompt().applying([
      signal(.promptSubmitted(promptID: "p2", markers: []), at: 20), signal(.toolStarted(name: "Bash"), at: 20.78),
    ])
    for kind in WriteKind.withNoLimitStanding {
      XCTAssertEqual(holds(working, kind, now: 22.11, leadRegion: region(since: 20.78)), [.agentWorking], "\(kind)")
    }
  }

  /// ⟲ cl5a's holds, the owner's draft and the rotation's holds stand over quiet lead rows: a teammate's report due, a
  /// teammate's view, a screen CommandOS can't read, a draft, a rotation hold, an input lock, a sub-agent's prompt.
  func testEveryOtherHoldStands() {
    let quiet = region()
    let due = AgentInputStateMachine.claudeAtPrompt()
      .applying(signal(.subAgent(SubAgentSignal(agentID: "av1o-mate-FAKE000000000001", event: .wentIdle)), at: 25))
    XCTAssertEqual(holds(due, leadRegion: quiet), [.teammateReportDue])
    XCTAssertEqual(holds(leadRegion: quiet, claudeView: .teammate(name: "v1o-mate")), [.claudeTeammateViewShown])
    XCTAssertEqual(holds(leadRegion: quiet, claudeView: .unclear), [.claudeScreenUnclear])
    let typed = AgentInputStateMachine.claudeAtPrompt().recordingUserInput(at: Clock.at(26), isSubmitKey: false)
    XCTAssertEqual(holds(typed, leadRegion: quiet), [.userTyping])
    let asks = AgentInputStateMachine.claudeAtPrompt()
      .applying(signal(.subAgent(SubAgentSignal(agentID: "a1", event: .permissionRequested(tool: "Bash"))), at: 25))
    XCTAssertEqual(holds(asks, leadRegion: quiet), [.permissionPrompt])
    let context = VerdictContext(
      writeGate: .allowed, terminal: ticking(), isRotationHold: true, isInputLocked: true, claudeView: .main,
      leadRegion: quiet)
    XCTAssertEqual(
      AgentInputStateMachine.claudeAtPrompt().injectionVerdict(for: .message, now: Clock.at(30), context: context).holds,
      [.rotationHold, .inputLocked])
  }

  /// ⟲ A later check's context keeps the region it was built with (`seeing`): the look it swaps is the box's only.
  func testSeeingAnotherBoxKeepsTheRegion() {
    let context = VerdictContext(writeGate: .allowed, terminal: ticking(), claudeView: .main, leadRegion: region())
    XCTAssertEqual(context.seeing(nil).leadRegion, region())
  }

  // MARK: The reading both verdict paths make

  /// A Claude pane that reported `version` itself (its status line; the launch's cached `--version` never counts,
  /// corc's A2), its screen's lead region proven at the bottom at 10 s, an input at `input` that may scroll only on
  /// the strict list (an arrow, say).
  private func reading(version: String?, provider: Provider = .claude, input: ClaudeLeadRegionWatch.InputScroll? = .unlessProven) throws -> LeadRegionReading? {
    let folder = try TempFolder()
    folders.append(folder)
    try folder.write("signals.jsonl", "")
    if let version {
      let stdin = Data(#"{"session_id":"s1","version":"\#(version)","context_window":{"context_window_size":200000,"used_percentage":null}}"#.utf8)
      try folder.append(
        "signals.jsonl",
        String(decoding: StatusLineProjection.line(stdin: stdin, agent: testAgent, generation: 1, at: Clock.at(1)), as: UTF8.self))
    }
    let subscription = provider == .claude ? Subscription.claudePersonal : Subscription.codexPersonal
    let signals = AgentPaneSignals(
      .init(
        agent: testAgent, generation: 1, subscription: subscription, spoolPath: folder.path("signals.jsonl"),
        launchedAt: Clock.at(0), launchVersion: version, expectsStatusLine: true)
    ).draining(now: Clock.at(2)).signals
    let snapshot = ClaudeLeadRegionWatch.Snapshot(
      sessionID: session, drawnThrough: 30, quietSince: Clock.at(20), bottomProvenAt: Clock.at(10),
      strictScrollInputAt: input.map { _ in Clock.at(15) })
    let screen = PaneScreen(rows: ["❯"], cursorRow: 0, cursorColumn: 2, isCursorVisible: false, isAlternateScreen: true)
    return ClaudeLeadRegion.reading(on: screen.with(leadRegion: snapshot), of: signals)
  }

  /// ⟲ corc's GO, review-cl5d LOW-3, lane-anyver P3: the region rule reads a lead region only on a version whose
  /// layout is proven (2.1.302, 2.1.303, 2.1.308, 2.1.310) — never on another, though every Claude version is written to — and
  /// never for Codex.
  /// On 2.1.303 and 2.1.308, whose scroll inputs a probe measured (lane-v1p; V1k 2.1.308's Z rows), an arrow keeps the
  /// proof; on 2.1.302 it ends it.
  func testTheReadingIsVersionGated() throws {
    XCTAssertEqual(try reading(version: "2.1.303")?.isAtBottom, true, "2.1.303: an arrow is proven harmless")
    XCTAssertEqual(try reading(version: "2.1.308")?.isAtBottom, true, "2.1.308: an arrow is proven harmless")
    XCTAssertEqual(try reading(version: "2.1.302")?.isAtBottom, false, "2.1.302: the strict list")
    XCTAssertEqual(try reading(version: "2.1.302", input: nil)?.isAtBottom, true, "2.1.302 with no such input")
    XCTAssertNil(try reading(version: "2.1.309"), "an unproven layout")
    XCTAssertNil(try reading(version: "2.1.296"))
    XCTAssertNil(try reading(version: nil))
    XCTAssertNil(try reading(version: "2.1.303", provider: .codex))
    XCTAssertNil(ClaudeLeadRegion.reading(on: nil, of: AgentPaneSignals(
      .init(agent: testAgent, generation: 1, subscription: .claudePersonal, spoolPath: "/private/tmp/none.jsonl",
            launchedAt: Clock.at(0), launchVersion: "2.1.303", expectsStatusLine: false))), "no view")
    XCTAssertEqual(SignalSupport.provenScrollInputVersions, ["2.1.303", "2.1.308", "2.1.310"])
    XCTAssertTrue(SignalSupport.provenScrollInputVersions.isSubset(of: SignalSupport.provenLayoutVersions))
    XCTAssertTrue(SignalSupport.isProvenScrollInputs("2.1.303 (Claude Code)"))
    XCTAssertTrue(SignalSupport.isProvenScrollInputs("2.1.308 (Claude Code)"))
    for version in ["2.1.302", "2.1.307", "2.1.309", nil] as [String?] {
      XCTAssertFalse(SignalSupport.isProvenScrollInputs(version))
    }
  }

  // MARK: The frame sequence (review-cl5d S2)

  /// ⟲ The tracker keeps the newest frame read, any bytes: a cursor move or a scroll is no visible output, and it is
  /// still a frame the view must have drawn.
  func testTheTrackerKeepsTheNewestFrameReadOfAnyBytes() {
    let tracker = TerminalModeTracker().feeding(Data("❯ ".utf8), at: Clock.at(1), sequence: 4)
    XCTAssertEqual(tracker.lastFrameSequence, 4)
    let moved = tracker.feeding(Data("\u{1B}[40;1H\u{1B}[34;3H".utf8), at: Clock.at(2), sequence: 5)
    XCTAssertEqual(moved.lastFrameSequence, 5)
    XCTAssertEqual(moved.lastVisibleOutputAt, Clock.at(1), "no visible output")
    XCTAssertNil(TerminalModeTracker().lastFrameSequence)
    XCTAssertEqual(moved.feeding(Data("x".utf8), at: Clock.at(3)).lastFrameSequence, 5, "a feed with no frame number keeps it")
  }
}
