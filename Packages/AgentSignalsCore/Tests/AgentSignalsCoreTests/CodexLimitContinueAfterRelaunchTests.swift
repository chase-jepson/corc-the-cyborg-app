import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// #86 I8: a limit's "continue" into a Codex pane relaunched during its wait. The pane's machine never holds that limit — its records start at its
/// launch — so the clearance names it (`LimitContinueClearance.relaunchedLimit`). It passes only on a pane nothing has happened in since its launch, on the
/// captured limit screen that Codex 0.166 redraws after `codex resume` (`i8-0166-resume-screens.txt`, stand-in). Everything else holds as before.
final class CodexLimitContinueAfterRelaunchTests: XCTestCase {
  private static let path = "codex/i8-0166-resume-screens.txt"
  private static let reset = Clock.at(1_000)
  private static let due = reset.addingTimeInterval(60)
  /// The limit the CLI reported before the relaunch, as the limit watch saved it.
  private static let hit = UsageLimitHit(subscription: .codexPersonal, window: .weekly, resetsAt: reset, observedAt: Clock.at(4))

  /// A captured screen, read as the App reads a pane: with its view's width, the name's last part (`r-resumed-80`).
  private func screen(_ name: String) throws -> PaneScreen {
    let width = try XCTUnwrap(Int(name.split(separator: "-").last ?? ""), name)
    return try CodexScreenFixture.screen(name, in: Self.path).viewed(columns: width)
  }

  /// The relaunched pane, its CLI started: a resumed Codex writes no record before its first prompt.
  private let relaunched = AgentInputStateMachine(subscription: .codexPersonal, generation: 2)

  private var quietTerminal: TerminalModeTracker {
    TerminalModeTracker().feeding(Data("\u{1B}[?2004h".utf8), at: Clock.at(0))
  }

  private func context(
    _ screen: PaneScreen, relaunchedLimit: UsageLimitHit? = hit, resume: LimitResume = .continueLine, due: Date = due
  ) -> VerdictContext {
    let reading = CodexScreenReader.read(screen, hasHadSubAgent: false, threadName: "I8 resume probe")
    return VerdictContext(
      writeGate: .allowed, terminal: quietTerminal, codexScreen: reading,
      limitContinue: LimitContinueClearance(due: due, resume: resume, relaunchedLimit: relaunchedLimit), codexLimitScreen: CodexLimitShapes.read(screen))
  }

  private func holds(
    _ machine: AgentInputStateMachine, kind: WriteKind = .limitContinue, at time: Date = due, checkpoint: VerdictCheckpoint = .beforePaste,
    _ context: VerdictContext
  ) -> [InjectionHold] {
    machine.injectionVerdict(for: kind, checkpoint: checkpoint, now: time, context: context).holds
  }

  // MARK: What a resumed Codex draws

  /// ⟲ The capture: after `codex resume` the limit's sentence is the transcript's last block again, over the idle main box — today's captured limit screen,
  /// read as such at 120 and 80 columns. The goal's own question ("Resume paused goal?") hides the cursor: no limit screen.
  func testAResumedCodexRedrawsTheLimitScreen() throws {
    XCTAssertEqual(CodexLimitShapes.read(try screen("p-hit-120")), .limitShown(isBoxIdle: true), "before the quit")
    for name in ["r-resumed-120", "r-resumed-80"] {
      XCTAssertEqual(CodexLimitShapes.read(try screen(name)), .limitShown(isBoxIdle: true), name)
      XCTAssertEqual(CodexScreenReader.read(try screen(name), hasHadSubAgent: false, threadName: "I8 resume probe"), .mainConversation, name)
    }
    for name in ["q-resumed-120", "q-resumed-80"] {
      XCTAssertEqual(CodexLimitShapes.read(try screen(name)), .notCaptured, name)
    }
  }

  // MARK: The exception

  /// ⟲ Due, on an untouched relaunched pane, on the redrawn limit screen with its empty box: allowed — the screen also answers the first-turn hold.
  func testAfterARelaunchTheContinuePassesOnAnUntouchedPane() throws {
    for name in ["r-resumed-120", "r-resumed-80"] {
      XCTAssertEqual(holds(relaunched, try context(screen(name))), [], name)
      XCTAssertEqual(holds(relaunched, at: Self.due.addingTimeInterval(3_600), try context(screen(name))), [], name)
    }
  }

  /// ⟲ M10: with no relaunched limit the clearance opens nothing here, as before (I2): no usage limit, and the first turn still pending.
  func testWithoutTheRelaunchedLimitItStillHoldsNoUsageLimit() throws {
    let held = holds(relaunched, try context(screen("r-resumed-120"), relaunchedLimit: nil))
    XCTAssertTrue(held.contains(.noUsageLimit))
    XCTAssertTrue(held.contains(.firstTurnPending))
  }

  /// ⟲ Never before its due time, by one second; never for a clearance due before the reset the CLI named.
  func testBeforeItsDueTimeItHolds() throws {
    XCTAssertTrue(holds(relaunched, at: Self.due.addingTimeInterval(-1), try context(screen("r-resumed-120"))).contains(.noUsageLimit))
    let early = try context(screen("r-resumed-120"), due: Self.reset.addingTimeInterval(-1))
    XCTAssertTrue(holds(relaunched, at: Self.due, early).contains(.noUsageLimit))
  }

  /// ⟲ F2: only a reset the CLI itself reported, after the hit.
  func testAResetNotAfterTheHitHolds() throws {
    for reset in [nil, Clock.at(3), Clock.at(4)] as [Date?] {
      let limit = UsageLimitHit(subscription: .codexPersonal, window: .weekly, resetsAt: reset, observedAt: Clock.at(4))
      XCTAssertTrue(holds(relaunched, try context(screen("r-resumed-120"), relaunchedLimit: limit)).contains(.noUsageLimit), "\(String(describing: reset))")
    }
  }

  /// ⟲ M11: an owner's key in the relaunched pane holds for good — the screen can't tell a goal the owner left paused (Esc at Codex's question) from the
  /// goal's limit, so the key is what says the owner chose.
  func testAKeySinceTheRelaunchHolds() throws {
    let esc = try screen("e-after-goal-esc-120")
    XCTAssertEqual(CodexLimitShapes.read(esc), .goalLimitShown(isBoxIdle: true), "Esc's screen reads as the goal's limit")
    let keyed = relaunched.recordingUserInput(at: Clock.at(500), isSubmitKey: false)
    XCTAssertTrue(holds(keyed, try context(esc, resume: .goalResume)).contains(.noUsageLimit))
    XCTAssertTrue(holds(keyed, at: Self.due.addingTimeInterval(86_400), try context(screen("r-resumed-120"))).contains(.noUsageLimit))
  }

  /// ⟲ Review LOW-1: a DIALOG key since the relaunch — one whose look read a captured overlay, which records no draft — holds too: the no-key
  /// clause stands on its own (`lastUserInputAt`), not on the draft's.
  func testADialogKeySinceTheRelaunchHolds() throws {
    let look = CodexOverlayLook(reading: .shows(.exec), framesTaken: 1, framesInFlight: 0)
    let keyed = relaunched.recordingUserInput(at: Clock.at(500), isSubmitKey: false, codexLook: look)
    XCTAssertFalse(keyed.hasUnsentDraft, "a dialog key: no draft")
    XCTAssertNotNil(keyed.lastUserInputAt)
    XCTAssertTrue(holds(keyed, try context(screen("r-resumed-120"))).contains(.noUsageLimit))
  }

  /// ⟲ A prompt or a turn since the relaunch: the pane moved on, and the limit it shows is its own or none.
  func testATurnSinceTheRelaunchHolds() throws {
    let turned = relaunched.applying([signal(.promptRecorded(markers: []), at: 600, generation: 2), signal(.turnEnded(TurnEnd()), at: 601, generation: 2)])
    XCTAssertTrue(holds(turned, try context(screen("r-resumed-120"))).contains(.noUsageLimit))
    let started = relaunched.applying(signal(.turnStarted(), at: 600, generation: 2))
    XCTAssertTrue(holds(started, try context(screen("r-resumed-120"))).contains(.noUsageLimit))
  }

  /// ⟲ Codex's "Resume paused goal?" over the relaunched goal holds: no limit screen, whatever the clearance types.
  func testTheGoalsResumeQuestionHolds() throws {
    for resume in [LimitResume.goalResume, .continueLine] {
      XCTAssertFalse(holds(relaunched, try context(screen("q-resumed-120"), resume: resume)).isEmpty, "\(resume)")
    }
  }

  /// ⟲ What it types must be what the screen asks: a plain limit takes no `/goal resume`.
  func testWhatTheScreenAsksMustMatch() throws {
    let held = holds(relaunched, try context(screen("r-resumed-120"), resume: .goalResume))
    XCTAssertTrue(held.contains(.limitScreenChanged))
    XCTAssertTrue(held.contains(.firstTurnPending), "a screen that doesn't pass answers nothing")
  }

  /// ⟲ A1: never a Claude pane.
  func testAClaudePaneNeverPasses() throws {
    let claude = AgentInputStateMachine(subscription: .claudePersonal, generation: 2)
    XCTAssertTrue(holds(claude, try context(screen("r-resumed-120"))).contains(.noUsageLimit))
  }

  /// ⟲ Every other write on the relaunched pane holds as before: the first-turn hold stays theirs, the clearance or not.
  func testEveryOtherWriteIsUnchanged() throws {
    for kind in WriteKind.allCases where kind != .limitContinue {
      XCTAssertTrue(holds(relaunched, kind: kind, try context(screen("r-resumed-120"))).contains(.firstTurnPending), "\(kind)")
    }
  }
}
