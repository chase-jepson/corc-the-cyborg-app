import struct AgentSignalsCore.SessionDependents
import AgentStateCore
import Foundation
import XCTest
@testable import SessionRotation

/// headed-89 U6, headed-mark H1 and H2: the owner's Claude Stop hook starts at every turn end, the handoff turn's too (`node` → a nested `claude` → an MCP server). What the CLI
/// starts outside the agent's turns is its own (lane-mark6 item 1, OrchestrationCore's `ProtectedOperationScan`): no banner names it as the agent's work, no look holds on it, and no
/// run at the mark passes it to be stopped. The run waits for it before the fresh session starts, and for one born since right before the switch, each for its own `helperWaitLimit`
/// (lane-mark4 item 1, lane-mark9 item 4). Corc never ends one by its own choice: one that outlives the wait sends the run back to a banner that names it as the CLI's, which holds until it ends or
/// Rotate Anyway passes it. A run with none running is as before.
final class CLIHelperWaitTests: XCTestCase {
  /// The CLI's own pid, which every direct child names as its parent.
  private let root: Int32 = 92_000
  /// Claude's Bash tool runs `sleep 900` in the background under its own zsh: the session's work.
  private var shell: ProtectedOperation { ProtectedOperation(kind: .process, name: "zsh", pid: 92_734, parent: root) }
  private var sleep: ProtectedOperation { ProtectedOperation(kind: .process, name: "sleep", pid: 92_741, parent: 92_734) }
  /// The hook's top process, as the wait sees it: `node`, which `/bin/sh -c` exec'd.
  private var hook: ProtectedOperation { ProtectedOperation(kind: .process, name: "node", pid: 93_001, parent: root) }

  /// One run over `scans` (background) and `helpers`, each answered in order. The clock moves on through `advances`, in order: so many waits of so many seconds each.
  private func run(
    _ fixture: RotationFixture, fraction: Double, protected: [ProtectedOperation] = [], scans: [[ProtectedOperation]] = [],
    helpers: [[ProtectedOperation]], advances: [(seconds: TimeInterval, times: Int)]
  ) async -> RotationStatus? {
    await fixture.control.queueBackgroundScans(scans)
    await fixture.control.queueHelperScans(helpers)
    let clock = fixture.clock
    async let made: [Int] = {
      var made: [Int] = []
      for advance in advances { made.append(await clock.advanceEachWait(by: advance.seconds, times: advance.times)) }
      return made
    }()
    await fixture.coordinator.observe(fixture.observation(fraction: fraction, protected: protected))
    let ended = await fixture.runEnd()
    let waits = await made
    XCTAssertEqual(waits, advances.map(\.times), "the waits the run took")
    return ended
  }

  /// `count` waits for helpers, one `helperLookPoll` each.
  private func helperWaits(_ count: Int) -> (seconds: TimeInterval, times: Int) { (RotationCoordinator.helperLookPoll, count) }

  /// Every status the run showed that names `name` in a process banner.
  private func named(_ name: String, in fixture: RotationFixture) -> [RotationStatus] {
    fixture.statuses.all.filter { status in
      switch status.wait {
      case .backgroundProcesses(let named)?, .processesKeepStarting(let named)?: named.contains { $0.name == name }
      default: false
      }
    }
  }

  /// Where each helper look came in the shared log, against the cutover and the old session's end.
  private func expectTheSwitchAfterTheLastHelperLook(_ fixture: RotationFixture, file: StaticString = #filePath, line: UInt = #line) async throws {
    let entries = await fixture.log.entries
    let places = await fixture.control.helperLookPlaces
    let last = try XCTUnwrap(places.last, "no helper look", file: file, line: line)
    let cutover = try XCTUnwrap(entries.firstIndex(of: "journal:cutoverWon"), "\(entries)", file: file, line: line)
    let end = try XCTUnwrap(entries.firstIndex(of: "end#1"), "\(entries)", file: file, line: line)
    XCTAssertLessThanOrEqual(last, cutover, "the switch came before the last helper look: \(entries)", file: file, line: line)
    XCTAssertLessThan(last, end, "the old session ended before the last helper look: \(entries)", file: file, line: line)
  }

  /// The first `looks` helper looks all came before the fresh session's launch, and the pane was never locked before it: the wait before the launch (lane-mark6 item 1).
  private func expectTheLaunchAfterHelperLooks(
    _ looks: Int, _ fixture: RotationFixture, file: StaticString = #filePath, line: UInt = #line
  ) async throws {
    let entries = await fixture.log.entries
    let places = await fixture.control.helperLookPlaces
    let launch = try XCTUnwrap(entries.firstIndex(of: "launch#2"), "no launch: \(entries)", file: file, line: line)
    XCTAssertGreaterThanOrEqual(places.count, looks, "\(places)", file: file, line: line)
    XCTAssertTrue(places.prefix(looks).allSatisfy { $0 <= launch }, "a launch came during the wait: \(places), \(entries)", file: file, line: line)
    let lock = entries.firstIndex(of: "lock#1") ?? entries.count
    XCTAssertGreaterThan(lock, launch, "the pane was locked during the wait before the launch: \(entries)", file: file, line: line)
  }

  // MARK: The wait before the launch (lane-mark6 item 1)

  /// ⟲ Mutant "no wait before the launch". Below the mark, the hook started at the handoff turn's end, and the background looks never list it. The run waits for it before the fresh
  /// session starts, 3 s, with the pane unlocked, and goes once it has ended: no "Waiting for … node", no rollback. A run that waited looks at its turn again before the launch.
  func testBelowTheMarkTheRunWaitsForTheHookBeforeItLaunches() async throws {
    let fixture = try await RotationFixture.make()

    let ended = await run(fixture, fraction: 0.85, helpers: [[hook], [hook], [hook], []], advances: [helperWaits(3)])

    XCTAssertEqual(ended?.phase, .rotated, "\(String(describing: ended?.lastRollback))")
    XCTAssertNil(ended?.lastRollback)
    XCTAssertEqual(named("node", in: fixture), [])
    try await expectTheLaunchAfterHelperLooks(4, fixture)
    await expectEqual(await fixture.control.helperLooks, 5, "the wait before the launch, then one look at the switch")
    await expectEqual(await fixture.log.count(prefix: "turn#"), 3, "the turn's look comes again after the wait: one more than a plain run's two")
    try await expectTheSwitchAfterTheLastHelperLook(fixture)
    await expectEqual(await fixture.coordinator.guards.goalRollbacks, 0)
    XCTAssertNil(ended?.stoppedNote)
  }

  /// ⟲ Mutant "no wait before the launch". At the mark, U6's own run: it began with zsh and sleep, the Bash tool's job, and the hook started at its handoff turn's end. The begin list
  /// stops sleep only; the run waits for the hook before it launches, and nothing names node: no banner, no kickoff, no owner's line.
  func testAtTheMarkTheBeginListStopsSleepAndTheRunWaitsForTheHook() async throws {
    let fixture = try await RotationFixture.make()
    let began = [shell, sleep]

    let ended = await run(
      fixture, fraction: 0.95, protected: began, scans: Array(repeating: began, count: 6), helpers: [[hook], [hook], [hook], []],
      advances: [helperWaits(3)])

    XCTAssertEqual(ended?.phase, .rotated, "\(String(describing: ended?.lastRollback))")
    XCTAssertEqual(ended?.stoppedNote, "Rotated at 95%. Corc stopped sleep.")
    let kickoff = try await unwrap(await fixture.launcher.lastKickoff)
    XCTAssertTrue(kickoff.contains("background process was still running: sleep."), kickoff)
    XCTAssertFalse(kickoff.contains("node"), kickoff)
    XCTAssertEqual(named("node", in: fixture), [])
    try await expectTheLaunchAfterHelperLooks(4, fixture)
    try await expectTheSwitchAfterTheLastHelperLook(fixture)
  }

  /// ⟲ (g) headed-mark H2, mutant "no wait before the launch": Rotate Now below the mark, and a 120 s hook starts at the handoff turn's end. No fresh session launches while it runs:
  /// the launch comes 120 s later, after its last sighting, and the old session ends only after that. Nothing is signaled: no successor ended, no process.
  func testH2NoFreshSessionLaunchesWhileAHookRuns() async throws {
    let fixture = try await RotationFixture.make()
    let started = fixture.clock.now()
    await fixture.coordinator.command(.rotateNow)

    let ended = await run(fixture, fraction: 0.5, helpers: Array(repeating: [hook], count: 120) + [[]], advances: [helperWaits(120)])

    XCTAssertEqual(ended?.phase, .rotated, "\(String(describing: ended?.lastRollback))")
    try await expectTheLaunchAfterHelperLooks(121, fixture)
    XCTAssertEqual(fixture.clock.now().timeIntervalSince(started), 120, accuracy: 0.001)
    await expectEqual(await fixture.log.count(prefix: "launch#"), 1)
    await expectEqual(await fixture.log.contains("end#2"), false, "a fresh session was ended")
    await expectEqual(await fixture.control.endedProcesses, [])
    try await expectTheSwitchAfterTheLastHelperLook(fixture)
  }

  /// ⟲ Mutant "the pane is locked for the wait": during the wait before the launch the pane takes input. The owner's key stops the run as it always did, "You typed", before any
  /// launch, and nothing is typed or cleared in his pane: the handoff request is the one write, and no lock ever came.
  func testAnOwnersKeyDuringTheWaitBeforeTheLaunchStopsTheRun() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.control.queueHelperScans(Array(repeating: [hook], count: 20))
    let clock = fixture.clock
    await fixture.coordinator.observe(fixture.observation(fraction: 0.85))
    let waited = await clock.advanceEachWait(by: RotationCoordinator.helperLookPoll, times: 2)
    XCTAssertEqual(waited, 2)

    await fixture.coordinator.activity(.userInput, of: fixture.first)
    let ended = await fixture.runEnd()

    await expectEqual(await fixture.coordinator.lastRollback, .youTyped)
    XCTAssertEqual(ended?.phase, .rolledBack)
    let entries = await fixture.log.entries
    XCTAssertFalse(entries.contains("lock#1"), "\(entries)")
    XCTAssertFalse(entries.contains("launch#2"), "\(entries)")
    XCTAssertFalse(entries.contains("end#1"), "\(entries)")
    XCTAssertEqual(entries.filter { $0.hasPrefix("write#1") }.count, 1, "\(entries)")
  }

  /// ⟲ (d), review-mark P6: Cancel during the wait before the launch, at the mark, where the next try starts at once. It ends nothing, and the next try waits for the same hook again
  /// whatever the episode now says: its looks never ask from a later start. It goes once the hook has ended.
  func testCancelDuringTheWaitEndsNothingAndTheNextTryWaitsAgain() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.control.queueHelperScans(Array(repeating: [hook], count: 3))
    let clock = fixture.clock
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
    _ = await clock.advanceEachWait(by: RotationCoordinator.helperLookPoll, times: 2)
    await fixture.coordinator.command(.cancel)
    let cancelled = await fixture.runEnd()
    XCTAssertEqual(cancelled?.phase, .rolledBack)
    await expectEqual(await fixture.log.contains("end#1"), false)
    await expectEqual(await fixture.log.contains("launch#2"), false)
    fixture.clock.advance(by: 30)

    let ended = await run(fixture, fraction: 0.95, helpers: [[hook], [hook], []], advances: [helperWaits(2)])

    XCTAssertEqual(ended?.phase, .rotated, "\(String(describing: ended?.lastRollback))")
    let places = await fixture.control.helperLookPlaces
    let entries = await fixture.log.entries
    let end = try XCTUnwrap(entries.firstIndex(of: "end#1"), "\(entries)")
    XCTAssertEqual(places.count, 7, "\(places)")
    XCTAssertTrue(places.prefix(5).allSatisfy { $0 < end }, "the old session ended while the hook ran: \(places), \(entries)")
  }

  // MARK: The helper wait (lane-mark4 item 1)

  /// The looks a run takes at the helper wait's end: one per `helperLookPoll`, and the first.
  private var helperWaits: Int { Int(RotationCoordinator.helperWaitLimit / RotationCoordinator.helperLookPoll) }

  /// A run whose hook outlives the helper wait, at `fraction`: it goes back to its banner.
  private func rollBackOverTheHook(_ fixture: RotationFixture, fraction: Double) async -> RotationStatus? {
    await run(fixture, fraction: fraction, helpers: Array(repeating: [hook], count: helperWaits + 5), advances: [helperWaits(helperWaits)])
  }

  /// ⟲ Mutant "the run goes on past the wait" (review-holds round 4, R4b). A hook that still runs 5 minutes after the first look that found it is never ended by Corc's choice: the run
  /// goes back to its banner, which names it as the CLI's, and nothing ends: no launch, no switch, no retire. Below the mark and at it. Not a failure; counted with the rollbacks the
  /// run retries.
  func testAHookPastFiveMinutesSendsTheRunBackNamedAndEndsNothing() async throws {
    for fraction in [0.85, 0.95] {
      let fixture = try await RotationFixture.make()
      let started = fixture.clock.now()

      let ended = await rollBackOverTheHook(fixture, fraction: fraction)

      let note = "\(fraction)"
      XCTAssertEqual(ended?.phase, .awaitingSafePoint, note)
      XCTAssertEqual(ended?.wait, .cliHelpersRunning([hook]), note)
      XCTAssertEqual(ended?.wait?.description, "Your CLI is still running node. Corc rotates once it ends. Rotate Anyway goes on now and ends it with this session.", note)
      await expectEqual(await fixture.coordinator.lastRollback, .cliHelpersStillRunning([hook]), note)
      await expectEqual(await fixture.log.contains("end#1"), false, note)
      await expectEqual(await fixture.log.contains("launch#2"), false, "a fresh session for a run that went back: \(note)")
      await expectEqual(await fixture.log.contains("journal:cutoverWon"), false, note)
      await expectEqual(await fixture.control.helperLooks, helperWaits + 1, note)
      XCTAssertEqual(fixture.clock.now().timeIntervalSince(started), RotationCoordinator.helperWaitLimit, accuracy: 0.001, note)
      await expectEqual(await fixture.coordinator.guards.consecutiveFailures, 0, note)
      await expectEqual(await fixture.coordinator.guards.goalRollbacks, 1, note)
      XCTAssertEqual(named("node", in: fixture), [], "named as the agent's work: \(note)")
      XCTAssertNil(ended?.stoppedNote, note)
    }
  }

  /// ⟲ Mutant "the helper wait is the run's one minute". A hook that ends at 4 minutes: the run waited for it, and goes on.
  func testAHookThatEndsAtFourMinutesLetsTheRunGoOn() async throws {
    let fixture = try await RotationFixture.make()
    let started = fixture.clock.now()

    let ended = await run(fixture, fraction: 0.85, helpers: Array(repeating: [hook], count: 240) + [[]], advances: [helperWaits(240)])

    XCTAssertEqual(ended?.phase, .rotated, "\(String(describing: ended?.lastRollback))")
    XCTAssertNil(ended?.lastRollback)
    XCTAssertEqual(fixture.clock.now().timeIntervalSince(started), 240, accuracy: 0.001)
    try await expectTheSwitchAfterTheLastHelperLook(fixture)
  }

  /// ⟲ lane-mark9 item 4, mutant "one budget for the run" (it pinned the reverse before): a hook waited for 4 minutes before the launch, then a Notification hook at the switch that
  /// never ends. That one gets its own 5 minutes from the look that first found it: the run goes back 9 minutes in, named with it, and the old session is never ended.
  func testAHookBornSinceGetsItsOwnFiveMinutesAtTheSwitch() async throws {
    let fixture = try await RotationFixture.make()
    let started = fixture.clock.now()
    let notification = ProtectedOperation(kind: .process, name: "terminal-notifier", pid: 93_500, parent: root)

    let ended = await run(
      fixture, fraction: 0.85, helpers: Array(repeating: [hook], count: 240) + [[]] + Array(repeating: [notification], count: 400),
      advances: [helperWaits(540)])

    XCTAssertEqual(ended?.phase, .awaitingSafePoint, "\(String(describing: ended?.lastRollback))")
    await expectEqual(await fixture.coordinator.lastRollback, .cliHelpersStillRunning([notification]))
    XCTAssertEqual(fixture.clock.now().timeIntervalSince(started), 240 + RotationCoordinator.helperWaitLimit, accuracy: 0.001)
    await expectEqual(await fixture.control.helperLooks, 241 + 301)
    await expectEqual(await fixture.log.contains("end#1"), false)
  }

  /// ⟲ Mutant "the helper wait is out of the run's one minute". At the mark, a hook the run waits 2 minutes for before the launch; then a late process held at the kickoff's look for
  /// 50 s of the run's one wait, which then ends. The run goes on.
  func testTheHelperWaitIsItsOwn() async throws {
    let fixture = try await RotationFixture.make()
    let build = ProtectedOperation(kind: .process, name: "npm", pid: 4_242, parent: root)
    let late = ProtectedOperation(kind: .process, name: "node", pid: 5_001, parent: root)
    let heldAtKickoff = Int(RotationCoordinator.lateWaitLimit / ProtectedOperation.heldAfter) - 5
    let kickoffLooks = Array(repeating: [build, late], count: heldAtKickoff + 1) + [[build]]

    let ended = await run(
      fixture, fraction: 0.95, protected: [build], scans: kickoffLooks + Array(repeating: [build], count: 4),
      helpers: Array(repeating: [hook], count: 120) + [[]], advances: [helperWaits(120), (ProtectedOperation.heldAfter, heldAtKickoff + 1)])

    XCTAssertEqual(ended?.phase, .rotated, "\(String(describing: ended?.lastRollback))")
    XCTAssertEqual(ended?.stoppedNote, "Rotated at 95%. Corc stopped npm.")
    await expectEqual(await fixture.control.helperLooks, 123, "121 before the launch, one at the switch and one in the look for git")
  }

  /// ⟲ Mutant "no hold at the safe point". After the run went back for the hook, the safe point holds while the tick's scan still lists it, below the mark and at it: no new handoff
  /// request. Once it has ended, the rotation goes by itself, with the handoff the agent already wrote (lane-mark12 item 9): no second handoff request.
  func testTheBannerHoldsUntilTheHookEndsThenTheRotationGoes() async throws {
    for fraction in [0.85, 0.95] {
      let note = "\(fraction)"
      let fixture = try await RotationFixture.make()
      _ = await rollBackOverTheHook(fixture, fraction: fraction)

      let held = await fixture.coordinator.observe(fixture.observation(fraction: fraction, cliHelpers: [hook]))
      XCTAssertEqual(held.wait, .cliHelpersRunning([hook]), note)
      XCTAssertEqual(held.phase, .awaitingSafePoint, note)
      await expectEqual(await fixture.log.count(prefix: "write#1"), 1, "a new handoff request while the hook ran: \(note)")

      await fixture.control.queueHelperScans([])
      await fixture.coordinator.observe(fixture.observation(fraction: fraction, cliHelpers: []))
      let ended = await fixture.runEnd()
      XCTAssertEqual(ended?.phase, .rotated, "\(note): \(String(describing: ended?.lastRollback))")
      await expectEqual(await fixture.log.count(prefix: "write#1"), 1, "a second handoff turn: \(note)")
    }
  }

  /// ⟲ lane-mark10 item 3 (headed-mark2 M4), mutant "a busy pane hides the hold": after the run went back for the hook, the banner keeps its words, with Rotate Anyway and Cancel,
  /// on every tick while the hook runs, also while the pane is busy: Claude prints while its Stop hooks run. Live, the hold words showed for 0.8 s, then "Rotating when the agent
  /// pauses." with Cancel alone, and Rotate Anyway could not be clicked. Once the hook ends, a busy pane says so again. Below the mark and at it.
  func testTheHoldBannerStaysWhileThePaneIsBusy() async throws {
    for fraction in [0.85, 0.95] {
      let note = "\(fraction)"
      let fixture = try await RotationFixture.make()
      let ended = await rollBackOverTheHook(fixture, fraction: fraction)
      XCTAssertEqual(ended?.wait, .cliHelpersRunning([hook]), note)
      let printing = RotationInputState.busy("The session is still printing.")
      for input in [printing, .atPrompt, printing, .busy("Claude is working.")] {
        let held = await fixture.coordinator.observe(fixture.observation(fraction: fraction, input: input, cliHelpers: [hook]))
        XCTAssertEqual(held.phase, .awaitingSafePoint, "\(note): \(input)")
        XCTAssertEqual(held.wait, .cliHelpersRunning([hook]), "\(note): \(input)")
      }
      await expectEqual(await fixture.log.count(prefix: "write#1"), 1, "a new handoff request while the hook ran: \(note)")

      let over = await fixture.coordinator.observe(fixture.observation(fraction: fraction, input: printing, cliHelpers: []))
      XCTAssertEqual(over.wait, .notAtPrompt("The session is still printing."), note)
    }
  }

  /// ⟲ The same for the agent's background process (headed-mark, the below-the-mark banner gone for 1.2 s), mutant "a busy pane hides the processes": while one holds, its banner
  /// stays with Rotate Anyway, also while the pane prints or the agent works. A draft's words still win: they say what to do. Rotate Anyway passes it, and the busy pane says so.
  func testTheProcessBannerStaysWhileThePaneIsBusy() async throws {
    let fixture = try await RotationFixture.make()
    let drafted = await fixture.coordinator.observe(fixture.observation(fraction: 0.85, input: .idleHold("You have text typed."), protected: [shell, sleep]))
    XCTAssertEqual(drafted.wait, .idleHold("You have text typed."))
    for input in [RotationInputState.atPrompt, .busy("The session is still printing."), .busy("Claude is working.")] {
      let held = await fixture.coordinator.observe(fixture.observation(fraction: 0.85, input: input, protected: [shell, sleep]))
      XCTAssertEqual(held.wait, .backgroundProcesses([shell, sleep]), "\(input)")
    }

    await fixture.coordinator.command(.rotateAnyway)
    let passed = await fixture.coordinator.observe(fixture.observation(fraction: 0.85, input: .busy("Claude is working."), protected: [shell, sleep]))
    XCTAssertEqual(passed.wait, .notAtPrompt("Claude is working."))
    await expectEqual(await fixture.log.contains("write#1"), false)
  }

  /// ⟲ lane-mark12 item 6 (review-mark3 R5-5), mutant "every input wait is a busy pane": the busy-pane rule is for the busy reason only. A usage limit, a full context and a
  /// failed turn keep their own words while a process holds: they say why no handoff can be asked now, which Rotate Anyway would not change. A busy pane keeps the process banner.
  func testTheBusyPaneRuleIsForTheBusyReasonOnly() async throws {
    let fixture = try await RotationFixture.make()
    let cases: [(RotationInputState, RotationWait)] = [
      (.limitBlocked, .notAtPrompt("usage limit")), (.contextExhausted, .notAtPrompt("context full")),
      (.turnFailed, .notAtPrompt("the last turn ended with an error")), (.busy("Claude is working."), .backgroundProcesses([shell, sleep])),
    ]
    for (input, wait) in cases {
      let observation = fixture.observation(fraction: 0.85, input: input, protected: [shell, sleep])
      XCTAssertEqual(SafePointRule.wait(for: observation, origin: .agentWritten, overriddenProcesses: []), wait, "\(input)")
    }
    let limited = await fixture.coordinator.observe(fixture.observation(fraction: 0.85, input: .limitBlocked, protected: [shell, sleep]))
    XCTAssertEqual(limited.wait, .notAtPrompt("usage limit"))
  }

  /// ⟲ lane-mark12 item 9 (headed-mark3 N3), mutants "Rotate Anyway only passes the hook" and "a second handoff turn": the owner's 360 s Stop hook from the handoff turn outlives the
  /// run's 5-minute wait before the launch, and the run goes back to its hold. The pane reads busy: that hook is its Stop phase. Rotate Anyway ends the named hook at the click, by
  /// its identity. Live, the click passed it, but the safe point then waited for the busy pane, which was the same hook, until it ended by itself; then a second handoff turn ran.
  /// Now the run goes on with the handoff the agent already wrote: one handoff request in all, then the switch.
  func testRotateAnywayEndsTheStopPhasesHookAndTheHandoffIsWrittenOnce() async throws {
    let fixture = try await RotationFixture.make()
    let stopHook = ProtectedOperation(kind: .process, name: "Python", pid: 93_101, parent: root, cliOwn: .hook, startMicroseconds: 42, isTurnEndHook: true)
    let ended = await run(fixture, fraction: 0.95, helpers: Array(repeating: [stopHook], count: helperWaits + 2), advances: [helperWaits(helperWaits)])
    XCTAssertEqual(ended?.wait, .cliHelpersRunning([stopHook]))
    await expectEqual(await fixture.log.count(prefix: "write#1"), 1)
    let busy = RotationInputState.busy("Claude is working.")
    let held = await fixture.coordinator.observe(fixture.observation(fraction: 0.95, input: busy, cliHelpers: [stopHook], stopPhase: [stopHook]))
    XCTAssertEqual(held.wait, .cliHelpersRunning([stopHook]))
    await expectEqual(await fixture.control.endedHooks, [], "ended before the click")

    await fixture.coordinator.command(.rotateAnyway)
    var isEnded = false
    for _ in 0..<200 where !isEnded {
      isEnded = await fixture.control.endedHooks == [AgentProcessIdentity(pid: 93_101, startMicroseconds: 42)]
      if !isEnded { try await Task.sleep(nanoseconds: 10_000_000) }
    }
    XCTAssertTrue(isEnded, "the click never ended the hook that holds the Stop phase")
    // The click's end never goes through launch recovery's end, which may stop a `git` (lane-mark13 item 1).
    await expectEqual(await fixture.control.endedProcesses, [])

    await fixture.control.queueHelperScans([])
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
    let rotated = await fixture.runEnd()
    XCTAssertEqual(rotated?.phase, .rotated, "\(String(describing: rotated?.lastRollback))")
    await expectEqual(await fixture.log.count(prefix: "write#1"), 1, "a second handoff turn")
  }

  /// ⟲ lane-mark16 (headed-mark7 R4, FIX), mutant "the go-on names no hook Corc ended": the hold of the owner's Stop hook and its `git`. The click while git runs ends nothing;
  /// once git is gone, Corc ends the hook (its end reached it running), and the run goes on to the switch. The done note names the hook as retire's are named: "Corc stopped
  /// Python." Live, the note said only "Rotated. The fresh session confirmed the handoff." though the hold had said Rotate Anyway "ends Python … with this session". The kickoff
  /// never names it. Control: a hook whose end reads not ended (it had ended by itself) is named nowhere.
  func testTheDoneNoteNamesTheHookCorcEndedForTheClick() async throws {
    for isReached in [true, false] {
      let fixture = try await RotationFixture.make()
      let stopHook = ProtectedOperation(kind: .process, name: "Python", pid: 93_601, parent: root, cliOwn: .hook, startMicroseconds: 52, isTurnEndHook: true)
      let git = ProtectedOperation(kind: .process, name: "git", pid: 93_602, parent: 93_601, startMicroseconds: 53)
      let ended = await run(fixture, fraction: 0.85, helpers: Array(repeating: [stopHook], count: helperWaits + 2), advances: [helperWaits(helperWaits)])
      XCTAssertEqual(ended?.wait, .cliHelpersRunning([stopHook]), "(\(isReached))")
      let busy = RotationInputState.busy("Claude is working.")
      await fixture.coordinator.observe(fixture.observation(fraction: 0.85, input: busy, cliHelpers: [stopHook, git], stopPhase: [stopHook]))
      await fixture.coordinator.command(.rotateAnyway)
      await fixture.coordinator.observe(fixture.observation(fraction: 0.85, input: busy, cliHelpers: [stopHook, git], stopPhase: [stopHook]))
      try await Task.sleep(nanoseconds: 100_000_000)
      await expectEqual(await fixture.control.endedHooks, [], "(\(isReached)) the click ended the hook while its git ran")

      // git is gone: Corc ends the hook, then the run goes on.
      await fixture.control.queueHookEndAnswers([isReached])
      await fixture.coordinator.observe(fixture.observation(fraction: 0.85, input: busy, cliHelpers: [stopHook], stopPhase: [stopHook]))
      var isBack = false
      for _ in 0..<200 where !isBack {
        let ends = await fixture.control.endedHooks.count
        let running = await fixture.coordinator.hooksEnding
        isBack = ends == 1 && running.isEmpty
        if !isBack { try await Task.sleep(nanoseconds: 10_000_000) }
      }
      XCTAssertTrue(isBack, "(\(isReached)) Corc never ended the hook once git was gone")
      await fixture.control.queueHelperScans([])
      await fixture.coordinator.observe(fixture.observation(fraction: 0.85))
      let rotated = await fixture.runEnd()

      XCTAssertEqual(rotated?.phase, .rotated, "(\(isReached)) \(String(describing: rotated?.lastRollback))")
      if isReached {
        XCTAssertEqual(rotated?.stoppedNote, "Rotated. Corc stopped Python.", "the done note named no hook Corc ended for the click")
      } else {
        XCTAssertNil(rotated?.stoppedNote, "the done note named a hook Corc's end never reached")
      }
      let kickoff = try await unwrap(await fixture.launcher.lastKickoff)
      XCTAssertFalse(kickoff.contains("Python"), "(\(isReached)) the kickoff named the owner's hook: \(kickoff)")
    }
  }

  /// ⟲ lane-mark16, mutant "an end that returns after Cancel is named": the click's end of the Stop hook is under way when the owner clicks Cancel; it returns ended after
  /// that. The owner's word went with Cancel, so no later done note names that hook.
  func testAHookEndThatReturnsAfterCancelIsNamedNowhere() async throws {
    let fixture = try await RotationFixture.make()
    let stopHook = ProtectedOperation(kind: .process, name: "Python", pid: 93_611, parent: root, cliOwn: .hook, startMicroseconds: 54, isTurnEndHook: true)
    let ended = await run(fixture, fraction: 0.85, helpers: Array(repeating: [stopHook], count: helperWaits + 2), advances: [helperWaits(helperWaits)])
    XCTAssertEqual(ended?.wait, .cliHelpersRunning([stopHook]))
    let gate = Beacon()
    await fixture.control.setHookEndGate(gate)
    let busy = RotationInputState.busy("Claude is working.")
    await fixture.coordinator.observe(fixture.observation(fraction: 0.85, input: busy, cliHelpers: [stopHook], stopPhase: [stopHook]))
    await fixture.coordinator.command(.rotateAnyway)
    var isUnderWay = false
    for _ in 0..<200 where !isUnderWay {
      isUnderWay = await fixture.control.endedHooks.count == 1
      if !isUnderWay { try await Task.sleep(nanoseconds: 10_000_000) }
    }
    XCTAssertTrue(isUnderWay, "the click never began the hook's end")

    await fixture.coordinator.command(.cancel)
    gate.signal()
    var isBack = false
    for _ in 0..<200 where !isBack {
      isBack = await fixture.coordinator.hooksEnding.isEmpty
      if !isBack { try await Task.sleep(nanoseconds: 10_000_000) }
    }
    XCTAssertTrue(isBack, "the hook's end never returned")
    await expectEqual(await fixture.coordinator.hooksEndedForTheClick, [], "an end that returned after Cancel would be named in a later done note")
  }

  /// ⟲ lane-mark13 item 1 (review-mark4 F1; its M1 survived the whole suite), mutants "no git guard at the click" and "a refused end drops the hook": Rotate Anyway on the hold of
  /// a Stop hook whose own `git` runs. While a look lists that `git`, the click ends nothing. Once it is gone, the end goes; the first one meets a `git` the hook started after that
  /// look, sends no signal and reports the hook running, so it stays told, and the next look's end ends it. Then no more ends.
  func testTheClickEndsNoHookWhileGitRunsAndTriesAgainAfterARefusal() async throws {
    let fixture = try await RotationFixture.make()
    let stopHook = ProtectedOperation(kind: .process, name: "Python", pid: 93_201, parent: root, cliOwn: .hook, startMicroseconds: 44, isTurnEndHook: true)
    let git = ProtectedOperation(kind: .process, name: "git", pid: 93_202, parent: 93_201, startMicroseconds: 45)
    let ended = await run(fixture, fraction: 0.95, helpers: Array(repeating: [stopHook], count: helperWaits + 2), advances: [helperWaits(helperWaits)])
    XCTAssertEqual(ended?.wait, .cliHelpersRunning([stopHook]))
    let busy = RotationInputState.busy("Claude is working.")
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95, input: busy, cliHelpers: [stopHook], stopPhase: [stopHook]))
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95, input: busy, cliHelpers: [stopHook, git], stopPhase: [stopHook]))
    await fixture.coordinator.command(.rotateAnyway)
    for _ in 0..<3 {
      await fixture.coordinator.observe(fixture.observation(fraction: 0.95, input: busy, cliHelpers: [stopHook, git], stopPhase: [stopHook]))
    }
    try await Task.sleep(nanoseconds: 100_000_000)
    await expectEqual(await fixture.control.endedHooks, [], "the click ended the hook while its git ran")

    await fixture.control.queueHookEndAnswers([false])
    let identity = AgentProcessIdentity(pid: 93_201, startMicroseconds: 44)
    for count in 1...2 {
      await fixture.coordinator.observe(fixture.observation(fraction: 0.95, input: busy, cliHelpers: [stopHook], stopPhase: [stopHook]))
      var isBack = false
      for _ in 0..<200 where !isBack {
        let ends = await fixture.control.endedHooks.count
        let running = await fixture.coordinator.hooksEnding
        isBack = ends == count && running.isEmpty
        if !isBack { try await Task.sleep(nanoseconds: 10_000_000) }
      }
      await expectEqual(await fixture.control.endedHooks, Array(repeating: identity, count: count), "end \(count)")
    }
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95, input: busy, cliHelpers: [stopHook], stopPhase: [stopHook]))
    try await Task.sleep(nanoseconds: 100_000_000)
    await expectEqual(await fixture.control.endedHooks.count, 2, "an ended hook was ended again")
    await expectEqual(await fixture.coordinator.hooksToEnd, [])
  }

  /// ⟲ lane-mark13 item 4 (review-mark4 F4), mutants "Rotate Anyway acts on what waits at the click" and "no check of the banner's wait": the process banner and the hook's hold
  /// put Rotate Anyway in the same place. Clicks drawn on other banners land on the owner's Stop hook's hold: one aimed at "Waiting for 1 background process: sleep", one at the
  /// sub-agents banner, one at another hook's hold, and one with no banner known. Each does nothing: the hook is neither ended nor passed, and its hold stays. The hold's own click
  /// ends it, as before.
  func testRotateAnywayEndsOnlyWhatTheClickedBannerNamed() async throws {
    let fixture = try await RotationFixture.make()
    let stopHook = ProtectedOperation(kind: .process, name: "Python", pid: 93_301, parent: root, cliOwn: .hook, startMicroseconds: 46, isTurnEndHook: true)
    let otherHook = ProtectedOperation(kind: .process, name: "Python", pid: 93_302, parent: root, cliOwn: .hook, startMicroseconds: 47, isTurnEndHook: true)
    let ended = await run(fixture, fraction: 0.95, helpers: Array(repeating: [stopHook], count: helperWaits + 2), advances: [helperWaits(helperWaits)])
    XCTAssertEqual(ended?.wait, .cliHelpersRunning([stopHook]))
    let busy = RotationInputState.busy("Claude is working.")
    let held = await fixture.coordinator.observe(fixture.observation(fraction: 0.95, input: busy, cliHelpers: [stopHook], stopPhase: [stopHook]))
    XCTAssertEqual(held.wait, .cliHelpersRunning([stopHook]))

    let elsewhere: [(String, RotateAnywayClick?)] = [
      ("the process banner", RotateAnywayClick(wait: .backgroundProcesses([sleep]))),
      ("the sub-agents banner", RotateAnywayClick(wait: .subAgentsRunning(SessionDependents(subAgents: 1)))),
      ("another hook's hold", RotateAnywayClick(wait: .cliHelpersRunning([otherHook]))),
      ("no banner", nil),
    ]
    for (aim, click) in elsewhere {
      await fixture.coordinator.rotateAnyway(click)
      let after = await fixture.coordinator.observe(fixture.observation(fraction: 0.95, input: busy, cliHelpers: [stopHook], stopPhase: [stopHook]))
      XCTAssertEqual(after.wait, .cliHelpersRunning([stopHook]), "a click aimed at \(aim) passed the hook")
    }
    try await Task.sleep(nanoseconds: 100_000_000)
    await expectEqual(await fixture.control.endedHooks, [], "a click aimed at another banner ended the owner's hook")

    await fixture.coordinator.rotateAnyway(RotateAnywayClick(wait: held.wait))
    var isEnded = false
    for _ in 0..<200 where !isEnded {
      isEnded = await fixture.control.endedHooks == [AgentProcessIdentity(pid: 93_301, startMicroseconds: 46)]
      if !isEnded { try await Task.sleep(nanoseconds: 10_000_000) }
    }
    XCTAssertTrue(isEnded, "the hold's own Rotate Anyway never ended its hook")
  }

  /// ⟲ lane-mark13 item 6 (review-mark4 F6), mutants "a stale look drops the owner's word" and "the word outlives another rollback": the newest look at the click was read before
  /// the hook showed in the Stop phase. The owner's word stays: the next look that lists it ends it. A second hook told the same way, its word still standing when the next run goes
  /// back because the owner typed, is told no more: a later look that lists it ends nothing.
  func testTheOwnersWordSurvivesAStaleLookAndGoesWithAnotherRollback() async throws {
    let fixture = try await RotationFixture.make()
    let stopHook = ProtectedOperation(kind: .process, name: "Python", pid: 93_501, parent: root, cliOwn: .hook, startMicroseconds: 49, isTurnEndHook: true)
    let ended = await run(fixture, fraction: 0.95, helpers: Array(repeating: [stopHook], count: helperWaits + 2), advances: [helperWaits(helperWaits)])
    XCTAssertEqual(ended?.wait, .cliHelpersRunning([stopHook]))
    let busy = RotationInputState.busy("Claude is working.")
    let stale = await fixture.coordinator.observe(fixture.observation(fraction: 0.95, input: busy, cliHelpers: [stopHook], stopPhase: []))
    XCTAssertEqual(stale.wait, .cliHelpersRunning([stopHook]))

    await fixture.coordinator.rotateAnyway(RotateAnywayClick(wait: stale.wait))
    try await Task.sleep(nanoseconds: 50_000_000)
    await expectEqual(await fixture.control.endedHooks, [], "ended a hook no look listed in the Stop phase")
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95, input: busy, cliHelpers: [stopHook], stopPhase: [stopHook]))
    var isEnded = false
    for _ in 0..<200 where !isEnded {
      isEnded = await fixture.control.endedHooks == [AgentProcessIdentity(pid: 93_501, startMicroseconds: 49)]
      if !isEnded { try await Task.sleep(nanoseconds: 10_000_000) }
    }
    XCTAssertTrue(isEnded, "a stale look at the click dropped the owner's word")

    // Another rollback: a second hook told, never listed while the next run ran, and the owner types into that run.
    let second = ProtectedOperation(kind: .process, name: "Python", pid: 93_502, parent: root, cliOwn: .hook, startMicroseconds: 50, isTurnEndHook: true)
    let fixture2 = try await RotationFixture.make()
    _ = await run(fixture2, fraction: 0.95, helpers: Array(repeating: [second], count: helperWaits + 2), advances: [helperWaits(helperWaits)])
    let stale2 = await fixture2.coordinator.observe(fixture2.observation(fraction: 0.95, input: busy, cliHelpers: [second], stopPhase: []))
    await fixture2.coordinator.rotateAnyway(RotateAnywayClick(wait: stale2.wait))
    await expectEqual(await fixture2.coordinator.hooksToEnd.map(\.identity), [second.identity])
    let gate = Beacon()
    await fixture2.control.setLockGate(gate)
    await fixture2.control.queueHelperScans([])
    await fixture2.coordinator.observe(fixture2.observation(fraction: 0.95))
    _ = await fixture2.control.locking.wait(seconds: 10)
    await fixture2.coordinator.activity(.userInput, of: fixture2.first)
    gate.signal()
    let back = await fixture2.runEnd()
    let phases = await fixture2.coordinator.phaseHistory
    XCTAssertTrue(phases.contains(.rolledBack), "\(phases), \(String(describing: back?.lastRollback))")
    XCTAssertNil(back?.automationOff, "\(String(describing: back))")
    XCTAssertEqual(back?.lastRollback, .youTyped, "\(String(describing: back))")
    await expectEqual(await fixture2.coordinator.hooksToEnd, [], "the owner's word outlived a rollback for his typing")
    await fixture2.coordinator.observe(fixture2.observation(fraction: 0.95, input: busy, cliHelpers: [second], stopPhase: [second]))
    try await Task.sleep(nanoseconds: 500_000_000)
    await expectEqual(await fixture2.control.endedHooks, [], "a hook told before another rollback was ended")
  }

  /// ⟲ lane-mark13 8b (headed-mark4, a kill live: Rotate Anyway on a hold before the request SIGTERMed the live session's MCP launcher before its handoff turn), mutants "the
  /// click ends any told hook the Stop phase lists" and "the click ends one while the pane is at its prompt": the click ends a hook at once only when it keeps the CLI in the Stop
  /// phase of a turn that ended: the pane busy, and the hook one of that turn's own end batch. A told hook the Stop phase lists that another stamp placed near the end, and the
  /// end batch's own hook while the pane is at its prompt (it holds no Stop phase), are passed: no signal at the click, the rotation goes on, and retire ends them with the old
  /// session. Both holds stand until the click (CT-260: hold until the owner clicks).
  func testTheClickEndsOnlyAHookThatHoldsTheStopPhaseOfAnEndedTurn() async throws {
    let cases: [(String, ProtectedOperation, RotationInputState)] = [
      ("a prompt's hook near the end", ProtectedOperation(kind: .process, name: "node", pid: 93_601, parent: root, cliOwn: .hook, startMicroseconds: 51),
       .busy("Claude is working.")),
      ("the end's own hook with the pane at its prompt", ProtectedOperation(kind: .process, name: "Python", pid: 93_602, parent: root, cliOwn: .hook, startMicroseconds: 52, isTurnEndHook: true),
       .atPrompt),
    ]
    for (note, hook, input) in cases {
      let fixture = try await RotationFixture.make()
      let ended = await run(fixture, fraction: 0.95, helpers: Array(repeating: [hook], count: helperWaits + 2), advances: [helperWaits(helperWaits)])
      XCTAssertEqual(ended?.wait, .cliHelpersRunning([hook]), note)
      let held = await fixture.coordinator.observe(fixture.observation(fraction: 0.95, input: .busy("Claude is working."), cliHelpers: [hook], stopPhase: [hook]))
      XCTAssertEqual(held.wait, .cliHelpersRunning([hook]), note)
      await fixture.coordinator.observe(fixture.observation(fraction: 0.95, input: input, cliHelpers: [hook], stopPhase: [hook]))
      await fixture.coordinator.rotateAnyway(RotateAnywayClick(wait: .cliHelpersRunning([hook])))
      let episode = await fixture.coordinator.episode
      XCTAssertTrue(episode.passes(hook), "the click never passed \(note)")
      try await Task.sleep(nanoseconds: 100_000_000)
      await expectEqual(await fixture.control.endedHooks, [], "the click ended \(note)")

      await fixture.control.queueHelperScans([[hook], [hook]])
      await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
      let rotated = await fixture.runEnd()
      XCTAssertEqual(rotated?.phase, .rotated, "\(note): \(String(describing: rotated?.lastRollback))")
      await expectEqual(await fixture.control.endedHooks, [], "the click ended \(note)")
      await expectEqual(await fixture.log.contains("end#1"), true, "retire never ended the old session: \(note)")
    }
  }

  /// ⟲ lane-mark13 item 5 (review-mark4 F5), mutant "the click ends Codex's notify": the same hold over a Codex session, its `notify` in the Stop phase. Rotate Anyway passes it
  /// and ends nothing at the click: Codex holds no prompt for its `notify`, and an end at the click killed it even when the rotation then failed. The rotation goes, and retire ends
  /// it with the old session, as before. On Claude the same click ends the hook at once (the tests above).
  func testRotateAnywayNeverEndsCodexsNotifyAtTheClick() async throws {
    let fixture = try await RotationFixture.make(account: .codexPersonal)
    let notify = ProtectedOperation(kind: .process, name: "node", pid: 93_401, parent: root, cliOwn: .hook, startMicroseconds: 48, isTurnEndHook: true)
    let ended = await run(fixture, fraction: 0.95, helpers: Array(repeating: [notify], count: helperWaits + 2), advances: [helperWaits(helperWaits)])
    XCTAssertEqual(ended?.wait, .cliHelpersRunning([notify]))
    let held = await fixture.coordinator.observe(fixture.observation(fraction: 0.95, input: .busy("Codex is working."), cliHelpers: [notify], stopPhase: [notify]))
    XCTAssertEqual(held.wait, .cliHelpersRunning([notify]))

    await fixture.coordinator.rotateAnyway(RotateAnywayClick(wait: held.wait))
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95, input: .busy("Codex is working."), cliHelpers: [notify], stopPhase: [notify]))
    try await Task.sleep(nanoseconds: 100_000_000)
    await expectEqual(await fixture.control.endedHooks, [], "the click ended Codex's notify")

    await fixture.control.queueHelperScans([])
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
    let rotated = await fixture.runEnd()
    XCTAssertEqual(rotated?.phase, .rotated, "\(String(describing: rotated?.lastRollback))")
    await expectEqual(await fixture.control.endedHooks, [], "the click ended Codex's notify")
    await expectEqual(await fixture.log.contains("end#1"), true, "retire never ended the old session")
  }

  /// ⟲ The kept handoff goes stale with any activity in the session: a turn there since its reply, and the next run asks for a new one. And a passed hook that holds no Stop phase
  /// is never ended at the click: retire ends it, as before.
  func testAKeptHandoffGoesWithActivityAndAHookOutsideTheStopPhaseIsNotEnded() async throws {
    let fixture = try await RotationFixture.make()
    let stopHook = ProtectedOperation(kind: .process, name: "Python", pid: 93_102, parent: root, cliOwn: .hook, startMicroseconds: 43)
    _ = await run(fixture, fraction: 0.95, helpers: Array(repeating: [stopHook], count: helperWaits + 2), advances: [helperWaits(helperWaits)])
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95, cliHelpers: [stopHook]))
    await fixture.coordinator.command(.rotateAnyway)
    await fixture.coordinator.activity(.turnStartedOnItsOwn, of: fixture.first)
    try await Task.sleep(nanoseconds: 100_000_000)
    await expectEqual(await fixture.control.endedHooks, [], "a hook outside the Stop phase was ended at the click")
    await expectEqual(await fixture.control.endedProcesses, [], "a hook outside the Stop phase was ended at the click")

    await fixture.control.queueHelperScans([])
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
    let rotated = await fixture.runEnd()
    XCTAssertEqual(rotated?.phase, .rotated, "\(String(describing: rotated?.lastRollback))")
    await expectEqual(await fixture.log.count(prefix: "write#1"), 2, "a stale handoff was used")
  }

  /// ⟲ Mutant "Rotate Anyway passes no hook". Rotate Anyway on that banner, the owner's own click, passes the hook it named: the rotation goes while it still runs, the run doesn't
  /// wait for it, and retire may end it with the old session.
  func testRotateAnywayPassesTheHook() async throws {
    let fixture = try await RotationFixture.make()
    _ = await rollBackOverTheHook(fixture, fraction: 0.85)

    await fixture.coordinator.command(.rotateAnyway)
    await fixture.control.queueHelperScans([[hook], [hook]])
    await fixture.coordinator.observe(fixture.observation(fraction: 0.85, cliHelpers: [hook]))
    let ended = await fixture.runEnd()

    XCTAssertEqual(ended?.phase, .rotated, "\(String(describing: ended?.lastRollback))")
    await expectEqual(await fixture.log.contains("end#1"), true)
    await expectEqual(await fixture.control.helperLooks, helperWaits + 3, "the second run waited for the passed hook")
  }

  /// ⟲ Mutant "a hook's rollback counts toward nothing". A hook that outlives the wait in two runs in a row: the rotation waits for Try Again, in the CLI's words.
  func testAHookThatOutlivesTwoWaitsHoldsUntilTryAgain() async throws {
    let fixture = try await RotationFixture.make()
    _ = await rollBackOverTheHook(fixture, fraction: 0.85)

    let waits = helperWaits
    await fixture.control.queueHelperScans(Array(repeating: [hook], count: waits + 5))
    let clock = fixture.clock
    async let advances = clock.advanceEachWait(by: RotationCoordinator.helperLookPoll, times: waits)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.85, cliHelpers: []))
    let ended = await fixture.runEnd(within: 20)
    _ = await advances

    XCTAssertEqual(ended?.phase, .pending)
    XCTAssertEqual(ended?.wait, .cliHelpersKeepRunning([hook]))
    XCTAssertEqual(
      ended?.wait?.description, "Your CLI kept running node past Corc's wait, so rotation is paused. Click Try Again when it ends.")
    await expectEqual(await fixture.log.contains("end#1"), false)
  }

  // MARK: A look that can't read (lane-mark6 item 2, review-mark F2)

  /// One run whose first helper look finds `first`; every look after it is stuck (no answer within `processReadDeadline`), `stuck` times, while the clock moves on through each of
  /// them and the poll between. After that, with `thenAnswers`, looks answer again, with nothing.
  private func runWithStuckLooks(
    _ first: [ProtectedOperation], fraction: Double, stuck: Int, thenAnswers: Bool = false
  ) async -> (RotationFixture, RotationStatus?, TimeInterval)? {
    guard let fixture = try? await RotationFixture.make() else { return nil }
    let started = fixture.clock.now()
    await fixture.control.queueHelperScans([first])
    await fixture.coordinator.observe(fixture.observation(fraction: fraction))
    let deadline = Date().addingTimeInterval(10)
    while await fixture.control.helperLooks < 1, Date() < deadline { try? await Task.sleep(nanoseconds: 5_000_000) }
    let gate = Beacon()
    await fixture.control.setHelperGate(gate)
    for _ in 0..<stuck {
      let isPolled = await fixture.clock.advanceWhenSleeping(by: RotationCoordinator.helperLookPoll)
      let isRead = await fixture.clock.advanceWhenSleeping(by: RotationCoordinator.processReadDeadline)
      guard isPolled, isRead else { break }
    }
    if thenAnswers {
      await fixture.control.setHelperGate(nil)
      _ = await fixture.clock.advanceWhenSleeping(by: RotationCoordinator.helperLookPoll)
    }
    let ended = await fixture.runEnd()
    gate.signal()
    return (fixture, ended, fixture.clock.now().timeIntervalSince(started))
  }

  /// The stuck looks a run takes before its wait for `limit` runs out: the first look that found one starts it, and each stuck look costs a poll and a read deadline.
  private func stuckLooks(within limit: TimeInterval) -> Int {
    Int((limit / (RotationCoordinator.helperLookPoll + RotationCoordinator.processReadDeadline)).rounded(.up))
  }

  /// ⟲ review-mark P4, mutant "a look that can't read goes on": a hook the wait already found, then every look can't read. The run never goes on to end the hook: it keeps waiting,
  /// and at the wait's end goes back named with what the last look that read found. No launch, no retire. Below the mark and at it.
  func testAnUnreadableLookNeverLetsAKnownHookDie() async throws {
    for fraction in [0.85, 0.95] {
      let note = "\(fraction)"
      let ran = await runWithStuckLooks([hook], fraction: fraction, stuck: stuckLooks(within: RotationCoordinator.helperWaitLimit))
      let (fixture, ended, elapsed) = try XCTUnwrap(ran, note)

      XCTAssertEqual(ended?.wait, .cliHelpersRunning([hook]), note)
      await expectEqual(await fixture.coordinator.lastRollback, .cliHelpersStillRunning([hook]), note)
      await expectEqual(await fixture.log.contains("end#1"), false, "the old session ended while its hook ran: \(note)")
      await expectEqual(await fixture.log.contains("launch#2"), false, note)
      XCTAssertGreaterThanOrEqual(elapsed, RotationCoordinator.helperWaitLimit, note)
    }
  }

  /// ⟲ review-mark P5, mutant "a look that can't read goes on": the same with git under the hook. Corc never stops git: the run waits for the hook and its git as the CLI's own
  /// (lane-mark14 L1), goes back named with both, and nothing ends. Below the mark and at it.
  func testAnUnreadableLookNeverLetsAHooksGitDie() async throws {
    let hooksGit = ProtectedOperation(kind: .process, name: "git", pid: 94_002, parent: 93_001)
    for fraction in [0.85, 0.95] {
      let note = "\(fraction)"
      let ran = await runWithStuckLooks([hook, hooksGit], fraction: fraction, stuck: stuckLooks(within: RotationCoordinator.helperWaitLimit))
      let (fixture, ended, _) = try XCTUnwrap(ran, note)

      XCTAssertEqual(ended?.wait, .cliHelpersRunning([hook, hooksGit]), note)
      await expectEqual(await fixture.coordinator.lastRollback, .cliHelpersStillRunning([hook, hooksGit]), note)
      await expectEqual(await fixture.log.contains("end#1"), false, "the old session ended while a hook's git ran: \(note)")
      await expectEqual(await fixture.log.contains("launch#2"), false, note)
    }
  }

  /// ⟲ Mutant "a look that can't read goes on, or rolls back at once": a few looks that can't read, then one that reads and finds the hook gone. The run waited through them, and goes
  /// on: it rotates, with no rollback.
  func testLooksThatCantReadThenOneThatReadsLetTheRunGoOn() async throws {
    let ran = await runWithStuckLooks([hook], fraction: 0.85, stuck: 3, thenAnswers: true)
    let (fixture, ended, elapsed) = try XCTUnwrap(ran)

    XCTAssertEqual(ended?.phase, .rotated, "\(String(describing: ended?.lastRollback))")
    XCTAssertNil(ended?.lastRollback)
    XCTAssertEqual(elapsed, 3 * (RotationCoordinator.helperLookPoll + RotationCoordinator.processReadDeadline) + RotationCoordinator.helperLookPoll, accuracy: 0.001)
    try await expectTheLaunchAfterHelperLooks(5, fixture)
  }

  // MARK: Git (lane-mark3 item 8)

  /// ⟲ Mutant "git goes on too": Corc never stops git. A `git` the CLI's own trees still run when the wait for the CLI's own runs out holds, as git always did: the CLI's own git,
  /// or the `git` a hook runs. It waits as the CLI's own does (lane-mark14 L1: before, it went back after the run's one minute as work that started during the handoff). The run goes
  /// back to its banner, which names git with the rest, and nothing ends: no launch, no switch, no retire. Below the mark and at it.
  func testTheCLIsOwnGitThatOutlivesTheWaitSendsTheRunBack() async throws {
    let ownGit = ProtectedOperation(kind: .process, name: "git", pid: 94_001, parent: root)
    let hooksGit = ProtectedOperation(kind: .process, name: "git", pid: 94_002, parent: 93_001)
    let waits = helperWaits
    for fraction in [0.85, 0.95] {
      for (name, running) in [("the CLI's own git", [ownGit]), ("a hook's git", [hook, hooksGit])] {
        let note = "\(name) at \(fraction)"
        let fixture = try await RotationFixture.make()
        let ended = await run(fixture, fraction: fraction, helpers: Array(repeating: running, count: waits + 5), advances: [helperWaits(waits)])

        XCTAssertEqual(ended?.wait, .cliHelpersRunning(running), note)
        await expectEqual(await fixture.coordinator.lastRollback, .cliHelpersStillRunning(running), note)
        await expectEqual(await fixture.log.contains("end#1"), false, note)
        await expectEqual(await fixture.log.contains("launch#2"), false, note)
        await expectEqual(await fixture.log.contains("journal:cutoverWon"), false, note)
        await expectEqual(await fixture.control.helperLooks, waits + 1, note)
        XCTAssertNil(ended?.stoppedNote, note)
      }
    }
  }

  // MARK: The plain path

  /// ⟲ Mutant "an extra look": a rotation with no helper running takes one look at helpers before the launch and one at the switch, and nothing else changes. Its log, below and at
  /// the mark, is the one before this change, and the clock never moved.
  func testAPlainRotationIsAsBefore() async throws {
    for fraction in [0.85, 0.95] {
      let fixture = try await RotationFixture.make()
      let started = fixture.clock.now()

      let ended = await run(fixture, fraction: fraction, helpers: [], advances: [])

      XCTAssertEqual(ended?.phase, .rotated, "\(fraction)")
      XCTAssertEqual(fixture.clock.now(), started, "\(fraction)")
      await expectEqual(await fixture.control.helperLooks, 2, "\(fraction)")
      let entries = await fixture.log.entries
      XCTAssertEqual(entries, Self.plainLog, "\(fraction)")
    }
  }

  /// ⟲ Mutant "a stuck helper look rolls back" (review-holds round 4, R4a, lane-mark4 item 6). The helper look is new on the plain path, so a read of it that doesn't answer in time,
  /// with nothing found before it, knows no helper: the run goes on and rotates, as it did with no such look. No `processesUnreadable`, no failure counted, and the log is a plain
  /// rotation's.
  func testAStuckHelperLookGoesOn() async throws {
    for fraction in [0.85, 0.95] {
      let fixture = try await RotationFixture.make()
      let gate = Beacon()
      await fixture.control.setHelperGate(gate)

      await fixture.coordinator.observe(fixture.observation(fraction: fraction))
      let advanced = await fixture.clock.advanceEachWait(by: RotationCoordinator.processReadDeadline, times: 2)
      let ended = await fixture.runEnd()
      gate.signal()

      XCTAssertEqual(advanced, 2, "\(fraction)")
      XCTAssertEqual(ended?.phase, .rotated, "\(fraction): \(String(describing: ended?.lastRollback))")
      XCTAssertNil(ended?.lastRollback, "\(fraction)")
      await expectEqual(await fixture.coordinator.guards.consecutiveFailures, 0, "\(fraction)")
      await expectEqual(await fixture.control.helperLooks, 2, "\(fraction)")
      let entries = await fixture.log.entries
      XCTAssertEqual(entries, Self.plainLog, "\(fraction)")
    }
  }

  /// ⟲ lane-mark14 item 5 (review-mark5 F6), mutant "the note comes from the whole tree's end": at the mark, the begin list stops sleep and a node job; retire leaves the node
  /// job running for a `git` under it, so the old tree is not ended and the journal says no `.retired`. The note still says what Corc did stop: "Corc stopped sleep." The
  /// control: with nothing left, the note names both.
  func testTheStoppedNoteNamesWhatRetireEndedWhileAGitSubtreeRuns() async throws {
    let job = ProtectedOperation(kind: .process, name: "node", pid: 92_800, parent: root)
    let began = [shell, sleep, job]
    for left in [Set<Int32>([92_800]), []] {
      let fixture = try await RotationFixture.make()
      await fixture.control.setRetireLeftForGit(left.isEmpty ? nil : left)

      let ended = await run(fixture, fraction: 0.95, protected: began, scans: Array(repeating: began, count: 6), helpers: [[]], advances: [])

      XCTAssertEqual(ended?.phase, .rotated, "\(String(describing: ended?.lastRollback))")
      let note = try XCTUnwrap(ended?.stoppedNote, "no stopped note with \(left) left")
      if left.isEmpty {
        XCTAssertTrue(note.contains("node"), note)
        await expectEqual(await fixture.log.contains("journal:retired.1"), true, "control: retired")
      } else {
        XCTAssertEqual(note, "Rotated at 95%. Corc stopped sleep.")
        await expectEqual(await fixture.log.contains("journal:retired.1"), false, "retired while a git subtree runs")
      }
    }
  }

  /// ⟲ lane-mark14 item 4 (review-mark5 R5-I), mutants "Rotation Off keeps the told hooks" and "no rotation due keeps them": the owner clicks Rotate Anyway on a Stop hook's
  /// hold while its `git` runs, so nothing ends and the hook stays told. Then the episode ends, on the look that finds the `git` gone: Rotation Off, the session opted out, or the
  /// reading back below every mark. Nothing ends the hook, then or later: no rotation needs it gone. The control, still due: the told hook ends once its `git` is gone.
  func testAToldHookIsNeverEndedOnceItsEpisodeEnded() async throws {
    for pass in ["Rotation Off", "opted out", "below every mark"] {
      let fixture = try await RotationFixture.make()
      let stopHook = ProtectedOperation(kind: .process, name: "Python", pid: 93_401, parent: root, cliOwn: .hook, startMicroseconds: 48, isTurnEndHook: true)
      let git = ProtectedOperation(kind: .process, name: "git", pid: 93_402, parent: 93_401, startMicroseconds: 49)
      let ended = await run(fixture, fraction: 0.95, helpers: Array(repeating: [stopHook], count: helperWaits + 2), advances: [helperWaits(helperWaits)])
      XCTAssertEqual(ended?.wait, .cliHelpersRunning([stopHook]), pass)
      let busy = RotationInputState.busy("Claude is working.")
      await fixture.coordinator.observe(fixture.observation(fraction: 0.95, input: busy, cliHelpers: [stopHook, git], stopPhase: [stopHook]))
      await fixture.coordinator.rotateAnyway(RotateAnywayClick(wait: .cliHelpersRunning([stopHook])))
      try await Task.sleep(nanoseconds: 100_000_000)
      await expectEqual(await fixture.control.endedHooks, [], "no end while git runs (\(pass))")
      await expectEqual(await fixture.coordinator.hooksToEnd.map(\.identity), [stopHook.identity], pass)

      let settings = pass == "Rotation Off" ? RotationTrigger(minimumNotice: 0, mode: .off) : RotationFixture.immediate
      let fraction = pass == "below every mark" ? 0.10 : 0.95
      let isOptedOut = pass == "opted out"
      // The look that ends the episode finds the `git` gone: it ends nothing, as it decides first.
      let quiet = await fixture.coordinator.observe(
        fixture.observation(fraction: fraction, input: busy, settings: settings, isOptedOut: isOptedOut, cliHelpers: [stopHook], stopPhase: [stopHook]))
      XCTAssertNil(quiet.wait, "no rotation waits any more (\(pass)): \(String(describing: quiet.wait))")
      for _ in 0..<3 {
        await fixture.coordinator.observe(
          fixture.observation(fraction: fraction, input: busy, settings: settings, isOptedOut: isOptedOut, cliHelpers: [stopHook], stopPhase: [stopHook]))
      }
      try await Task.sleep(nanoseconds: 200_000_000)
      await expectEqual(await fixture.control.endedHooks, [], "Corc ended the owner's hook after \(pass): no rotation needs it gone")
      await expectEqual(await fixture.coordinator.hooksToEnd, [], pass)
    }
    let fixture = try await RotationFixture.make()
    let stopHook = ProtectedOperation(kind: .process, name: "Python", pid: 93_403, parent: root, cliOwn: .hook, startMicroseconds: 50, isTurnEndHook: true)
    let git = ProtectedOperation(kind: .process, name: "git", pid: 93_404, parent: 93_403, startMicroseconds: 51)
    _ = await run(fixture, fraction: 0.95, helpers: Array(repeating: [stopHook], count: helperWaits + 2), advances: [helperWaits(helperWaits)])
    let busy = RotationInputState.busy("Claude is working.")
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95, input: busy, cliHelpers: [stopHook, git], stopPhase: [stopHook]))
    await fixture.coordinator.rotateAnyway(RotateAnywayClick(wait: .cliHelpersRunning([stopHook])))
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95, input: busy, cliHelpers: [stopHook], stopPhase: [stopHook]))
    var isEnded = false
    for _ in 0..<200 where !isEnded {
      isEnded = await fixture.control.endedHooks == [AgentProcessIdentity(pid: 93_403, startMicroseconds: 50)]
      if !isEnded { try await Task.sleep(nanoseconds: 10_000_000) }
    }
    XCTAssertTrue(isEnded, "control: a told hook still due never ended once its git was gone")
  }

  /// ⟲ lane-mark14 item 8 (review-mark5: the dedupe's mutant survived), mutant "a look starts a second end of a hook whose end runs": the owner's told hook's end takes its grace
  /// (up to 3 s) off the pipeline. Looks during it start no second end of the same hook: one end, one signal round.
  func testALookWhileAToldHooksEndRunsStartsNoSecondEnd() async throws {
    let fixture = try await RotationFixture.make()
    let stopHook = ProtectedOperation(kind: .process, name: "Python", pid: 93_405, parent: root, cliOwn: .hook, startMicroseconds: 52, isTurnEndHook: true)
    _ = await run(fixture, fraction: 0.95, helpers: Array(repeating: [stopHook], count: helperWaits + 2), advances: [helperWaits(helperWaits)])
    let busy = RotationInputState.busy("Claude is working.")
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95, input: busy, cliHelpers: [stopHook], stopPhase: [stopHook]))
    let gate = Beacon()
    await fixture.control.setHookEndGate(gate)
    await fixture.coordinator.rotateAnyway(RotateAnywayClick(wait: .cliHelpersRunning([stopHook])))
    var isRunning = false
    for _ in 0..<200 where !isRunning {
      isRunning = await fixture.control.endedHooks.count == 1
      if !isRunning { try await Task.sleep(nanoseconds: 10_000_000) }
    }
    XCTAssertTrue(isRunning, "control: the click never started the end")
    for _ in 0..<3 {
      await fixture.coordinator.observe(fixture.observation(fraction: 0.95, input: busy, cliHelpers: [stopHook], stopPhase: [stopHook]))
    }
    try await Task.sleep(nanoseconds: 100_000_000)
    await expectEqual(await fixture.control.endedHooks.count, 1, "a look started a second end of the hook whose end runs")
    gate.signal()
  }

  // MARK: lane-mark14 L1 (headed-mark5 R5, R8b): a git in the CLI's own trees keeps their class

  /// ⟲ headed-mark5 R5, mutant "the CLI's own git is work that started during the handoff": the handoff turn's two Stop hooks, a and g, and the `git` g starts 0.3 s after its
  /// Stop. The launch waits for all three as the CLI's own, past the run's one-minute late wait, for the hooks' 5 minutes, and goes back named with git among them, ending nothing.
  /// Live, it went back at +70 s as "background processes started during the handoff: git", with "Rotate Anyway stops it." (a no-op) and a floating ask to stop git; once git ended, a
  /// second handoff turn ran. Now the hold names the hooks and git, its click waits for git, and once all three end the run goes on by itself with the handoff already written.
  func testTheCLIsOwnGitWaitsAsItsHookDoesAndTheHandoffIsWrittenOnce() async throws {
    let fixture = try await RotationFixture.make()
    let hookA = ProtectedOperation(kind: .process, name: "Python", pid: 93_701, parent: root, cliOwn: .hook, startMicroseconds: 70)
    let hookG = ProtectedOperation(kind: .process, name: "Python", pid: 93_702, parent: root, cliOwn: .hook, startMicroseconds: 71)
    let git = ProtectedOperation(kind: .process, name: "git", pid: 93_703, parent: 93_702, startMicroseconds: 72)
    XCTAssertLessThan(RotationCoordinator.lateWaitLimit, RotationCoordinator.helperWaitLimit, "control: the late wait is the shorter one")

    let ended = await run(fixture, fraction: 0.95, helpers: Array(repeating: [hookA, hookG, git], count: helperWaits + 2), advances: [helperWaits(helperWaits)])

    XCTAssertEqual(ended?.wait, .cliHelpersRunning([hookA, hookG, git]), "\(String(describing: ended?.lastRollback))")
    await expectEqual(await fixture.coordinator.lastRollback, .cliHelpersStillRunning([hookA, hookG, git]))
    XCTAssertEqual(
      ended?.wait?.description,
      "Your CLI is still running Python (2), git. Corc rotates once they end. Rotate Anyway goes on once git ends and ends Python (2) with this session.")
    await expectEqual(await fixture.log.count(prefix: "write#1"), 1)
    await expectEqual(await fixture.log.contains("launch#2"), false, "launched while the CLI's own ran")

    // All three end on their own: the run goes on by itself, with the handoff the agent wrote.
    await fixture.control.queueHelperScans([])
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
    let rotated = await fixture.runEnd()
    XCTAssertEqual(rotated?.phase, .rotated, "\(String(describing: rotated?.lastRollback))")
    await expectEqual(await fixture.log.count(prefix: "write#1"), 1, "a second handoff turn")
  }

  /// ⟲ headed-mark5 R8b, the same mutant: the owner's Notification hook b, passed by Rotate Anyway, starts `git` inside the handoff turn. The launch waits for that `git` as the
  /// CLI's own; past 5 minutes the run goes back to a hold of git alone: no Rotate Anyway in its words, and nothing a click could pass. Once git ends, the run goes on by itself
  /// with the handoff already written. Live, it went back as late work, then paused for Try Again: the overnight stall.
  func testAGitUnderAPassedHookHoldsAsGitAndGoesOnByItself() async throws {
    let fixture = try await RotationFixture.make()
    let hook = ProtectedOperation(kind: .process, name: "Python", pid: 93_711, parent: root, cliOwn: .hook, startMicroseconds: 73)
    let git = ProtectedOperation(kind: .process, name: "git", pid: 93_712, parent: 93_711, startMicroseconds: 74)
    let held = await run(fixture, fraction: 0.85, helpers: Array(repeating: [hook], count: helperWaits + 2), advances: [helperWaits(helperWaits)])
    XCTAssertEqual(held?.wait, .cliHelpersRunning([hook]))
    await fixture.coordinator.observe(fixture.observation(fraction: 0.85, cliHelpers: [hook]))
    await fixture.coordinator.rotateAnyway(RotateAnywayClick(wait: .cliHelpersRunning([hook])))

    let ended = await run(fixture, fraction: 0.85, helpers: Array(repeating: [hook, git], count: helperWaits + 2), advances: [helperWaits(helperWaits)])

    XCTAssertEqual(ended?.wait, .cliHelpersRunning([git]), "\(String(describing: ended?.lastRollback))")
    XCTAssertEqual(ended?.wait?.description, "Your CLI is still running git. Corc rotates once it ends.")
    XCTAssertFalse(RotationWait.hasRotateAnyway([git]))
    await expectEqual(await fixture.log.count(prefix: "write#1"), 1)

    await fixture.control.queueHelperScans([])
    await fixture.coordinator.observe(fixture.observation(fraction: 0.85))
    let rotated = await fixture.runEnd()
    XCTAssertEqual(rotated?.phase, .rotated, "\(String(describing: rotated?.lastRollback))")
    await expectEqual(await fixture.log.count(prefix: "write#1"), 1, "a second handoff turn")
  }

  /// ⟲ lane-mark16 item 8 (review-mark6 R9 F9), mutant "the kickoff looks for every pass": Rotate Anyway passed only the CLI's own hook, which the kickoff never names. The run
  /// takes no look of its own before the kickoff: its looks at the agent's work are a plain rotation's two, at the cutover. (A pass of the agent's npm takes its look:
  /// StopAtTheMarkTests.)
  func testAPassOfTheCLIsOwnAloneTakesNoKickoffLook() async throws {
    let fixture = try await RotationFixture.make()
    let hook = ProtectedOperation(kind: .process, name: "Python", pid: 93_721, parent: root, cliOwn: .hook, startMicroseconds: 75)
    let held = await run(fixture, fraction: 0.85, helpers: Array(repeating: [hook], count: helperWaits + 2), advances: [helperWaits(helperWaits)])
    XCTAssertEqual(held?.wait, .cliHelpersRunning([hook]), "\(String(describing: held?.lastRollback))")
    await fixture.coordinator.observe(fixture.observation(fraction: 0.85, cliHelpers: [hook]))
    await fixture.coordinator.rotateAnyway(RotateAnywayClick(wait: .cliHelpersRunning([hook])))
    let before = await fixture.log.count(prefix: "scan#")

    await fixture.control.queueHelperScans([])
    await fixture.coordinator.observe(fixture.observation(fraction: 0.85, cliHelpers: [hook]))
    let rotated = await fixture.runEnd()

    XCTAssertEqual(rotated?.phase, .rotated, "\(String(describing: rotated?.lastRollback))")
    let looks = await fixture.log.count(prefix: "scan#") - before
    XCTAssertEqual(looks, 2, "a pass of the CLI's own alone took a look before the kickoff")
  }

  /// ⟲ lane-mark16 item 6 (review-mark6 MN), mutant "a rollback for git alone drops the told hooks": the owner's Rotate Anyway told Corc to end a Stop hook that no look has
  /// shown in the Stop phase yet; the next run goes back for the agent's own `git` alone at its last look (lane-mark15 item 2). That rollback holds as git, and it keeps the
  /// owner's word too: the hook stays told, as it does through a rollback for the CLI's own.
  func testARollbackForGitAloneKeepsTheHooksTheOwnerToldCorcToEnd() async throws {
    let fixture = try await RotationFixture.make()
    let stopHook = ProtectedOperation(kind: .process, name: "Python", pid: 93_511, parent: root, cliOwn: .hook, startMicroseconds: 51, isTurnEndHook: true)
    let git = ProtectedOperation(kind: .process, name: "git", pid: 93_512)
    let held = await run(fixture, fraction: 0.85, helpers: Array(repeating: [stopHook], count: helperWaits + 2), advances: [helperWaits(helperWaits)])
    XCTAssertEqual(held?.wait, .cliHelpersRunning([stopHook]), "\(String(describing: held?.lastRollback))")
    let busy = RotationInputState.busy("Claude is working.")
    let stale = await fixture.coordinator.observe(fixture.observation(fraction: 0.85, input: busy, cliHelpers: [stopHook], stopPhase: []))
    await fixture.coordinator.rotateAnyway(RotateAnywayClick(wait: stale.wait))
    await expectEqual(await fixture.coordinator.hooksToEnd.map(\.identity), [stopHook.identity], "control: the click told Corc to end it")

    await fixture.control.queueHelperScans([])
    await fixture.control.queueBackgroundScans([[git], [git]])
    await fixture.coordinator.observe(fixture.observation(fraction: 0.85))
    _ = await fixture.clock.advanceWhenSleeping(by: ProtectedOperation.heldAfter)
    let back = await fixture.runEnd()

    await expectEqual(await fixture.coordinator.lastRollback, .backgroundProcessesStarted([git]), "\(String(describing: back))")
    await expectEqual(
      await fixture.coordinator.hooksToEnd.map(\.identity), [stopHook.identity], "MN: a rollback for git alone dropped the hooks the owner told Corc to end")
  }

  // MARK: lane-mark15 L1b (headed-mark6 R1, R2b): the safe point keeps a git in the CLI's own trees in the CLI's own hold

  /// ⟲ headed-mark6 R1, mutant "the safe point's process rule wins over the CLI's own hold": the run went back for the handoff turn's hooks a and g and the `git` g runs. The pane's
  /// scan lists that `git` as a protected operation too (git always holds), and 0.5 s later "Waiting for git to finish." with Cancel alone took the hold's place: the owner could
  /// not pass the hooks while git ran. Now the hold stays, hooks and git named, with Rotate Anyway; the click passes the hooks; the hold names git alone; once git ends the run
  /// goes on by itself, with the handoff already written.
  func testTheCLIsOwnHoldStaysWhileItsGitRunsAndTheClickPassesTheHooks() async throws {
    let fixture = try await RotationFixture.make()
    let hookA = ProtectedOperation(kind: .process, name: "Python", pid: 93_741, parent: root, cliOwn: .hook, startMicroseconds: 80)
    let hookG = ProtectedOperation(kind: .process, name: "Python", pid: 93_742, parent: root, cliOwn: .hook, startMicroseconds: 81)
    let git = ProtectedOperation(kind: .process, name: "git", pid: 93_743, parent: 93_742, startMicroseconds: 82)
    let ended = await run(fixture, fraction: 0.85, helpers: Array(repeating: [hookA, hookG, git], count: helperWaits + 2), advances: [helperWaits(helperWaits)])
    XCTAssertEqual(ended?.wait, .cliHelpersRunning([hookA, hookG, git]), "\(String(describing: ended?.lastRollback))")

    await fixture.coordinator.observe(fixture.observation(fraction: 0.85, protected: [git], cliHelpers: [hookA, hookG, git]))

    let shown = await fixture.coordinator.status
    XCTAssertEqual(shown.wait, .cliHelpersRunning([hookA, hookG, git]), "the scan's git took the CLI's own hold's place")
    XCTAssertTrue(RotationWait.hasRotateAnyway([hookA, hookG, git]))
    await fixture.coordinator.rotateAnyway(RotateAnywayClick(wait: .cliHelpersRunning([hookA, hookG, git])))
    await fixture.coordinator.observe(fixture.observation(fraction: 0.85, protected: [git], cliHelpers: [hookA, hookG, git]))
    await expectEqual(await fixture.coordinator.status.wait, .cliHelpersRunning([git]), "after the click the hold names git alone")
    await expectEqual(await fixture.log.contains("launch#2"), false, "launched while git ran")

    // git ends: the run goes on by itself, with the handoff the agent wrote.
    await fixture.control.queueHelperScans([])
    await fixture.coordinator.observe(fixture.observation(fraction: 0.85, cliHelpers: [hookA, hookG]))
    let rotated = await fixture.runEnd()
    XCTAssertEqual(rotated?.phase, .rotated, "\(String(describing: rotated?.lastRollback))")
    await expectEqual(await fixture.log.count(prefix: "write#1"), 1, "a second handoff turn")
  }

  /// ⟲ headed-mark6 R2b, the same mutant: the hold of git alone, from a git under a hook Rotate Anyway passed, stays "Your CLI is still running git." while the scan lists that git
  /// as a protected operation; it never flips to the process banner. Control: with no CLI-own hold, the CLI's own git holds the safe point as git, as always.
  func testAHoldOfTheCLIsOwnGitAloneNeverFlipsToTheProcessBanner() async throws {
    let fixture = try await RotationFixture.make()
    let hook = ProtectedOperation(kind: .process, name: "Python", pid: 93_751, parent: root, cliOwn: .hook, startMicroseconds: 83)
    let git = ProtectedOperation(kind: .process, name: "git", pid: 93_752, parent: 93_751, startMicroseconds: 84)
    let held = await run(fixture, fraction: 0.85, helpers: Array(repeating: [hook], count: helperWaits + 2), advances: [helperWaits(helperWaits)])
    XCTAssertEqual(held?.wait, .cliHelpersRunning([hook]))
    await fixture.coordinator.observe(fixture.observation(fraction: 0.85, cliHelpers: [hook]))
    await fixture.coordinator.rotateAnyway(RotateAnywayClick(wait: .cliHelpersRunning([hook])))
    let ended = await run(fixture, fraction: 0.85, helpers: Array(repeating: [hook, git], count: helperWaits + 2), advances: [helperWaits(helperWaits)])
    XCTAssertEqual(ended?.wait, .cliHelpersRunning([git]), "\(String(describing: ended?.lastRollback))")

    for _ in 0..<3 {
      await fixture.coordinator.observe(fixture.observation(fraction: 0.85, protected: [git], cliHelpers: [hook, git]))
      await expectEqual(await fixture.coordinator.status.wait, .cliHelpersRunning([git]), "the hold flipped to the process banner")
    }

    let plain = try await RotationFixture.make()
    await plain.coordinator.observe(plain.observation(fraction: 0.85, protected: [git], cliHelpers: [git]))
    await plain.coordinator.command(.rotateNow)
    await plain.coordinator.observe(plain.observation(fraction: 0.85, protected: [git], cliHelpers: [git]))
    await expectEqual(await plain.coordinator.status.wait, .backgroundProcesses([git]), "control: the CLI's own git holds as git")
  }

  /// ⟲ lane-mark16 item 6 (review-mark6 MK), mutant "the hold names no own git": the run went back for the hook a alone; then a starts `git`. The hold names that `git` with a,
  /// and its words say the click goes on only once git ends. Without it the hold named a alone and said "goes on now" while git ran.
  func testTheCLIsOwnHoldNamesAGitItsHookStartedAfterTheRollback() async throws {
    let fixture = try await RotationFixture.make()
    let hook = ProtectedOperation(kind: .process, name: "Python", pid: 93_791, parent: root, cliOwn: .hook, startMicroseconds: 85)
    let git = ProtectedOperation(kind: .process, name: "git", pid: 93_792, parent: 93_791, startMicroseconds: 86)
    let held = await run(fixture, fraction: 0.85, helpers: Array(repeating: [hook], count: helperWaits + 2), advances: [helperWaits(helperWaits)])
    XCTAssertEqual(held?.wait, .cliHelpersRunning([hook]), "\(String(describing: held?.lastRollback))")

    await fixture.coordinator.observe(fixture.observation(fraction: 0.85, protected: [git], cliHelpers: [hook, git]))

    let shown = await fixture.coordinator.status
    XCTAssertEqual(shown.wait, .cliHelpersRunning([hook, git]), "MK: the hold named its hook's git nowhere")
    XCTAssertEqual(
      shown.wait?.description,
      "Your CLI is still running Python, git. Corc rotates once they end. Rotate Anyway goes on once git ends and ends Python with this session.")
  }

  /// ⟲ headed-mark6 R5 data (words): Claude's own git calls flashed as "git, Python, Python, git, git-remote-http, git". git and its helpers read as one "git"; lane-mark16 item
  /// 5 (review-mark6 R9 F5), mutant "a name hides how many it stands for": each name once, with how many processes it stands for.
  func testGitAndItsHelpersAreNamedOnceInTheCLIsOwnWords() {
    let pythons = [93_771, 93_775].map { ProtectedOperation(kind: .process, name: "Python", pid: Int32($0), parent: root, cliOwn: .hook) }
    let gits = [("git", 93_772), ("git-remote-http", 93_773), ("git", 93_774)].map { ProtectedOperation(kind: .process, name: $0.0, pid: Int32($0.1), parent: root) }
    XCTAssertEqual(RotationWait.cliHelperNames([gits[0], pythons[0], pythons[1], gits[1], gits[2]]), "git (3), Python (2)")
    XCTAssertEqual(
      RotationRunWait(step: .launch, processes: [pythons[0], gits[0], gits[1]]).description, "Waiting for your CLI to finish Python, git (2) before the fresh session starts.")
  }

  /// ⟲ lane-mark16 item 5 (review-mark6 R9 F5), mutants "a name hides how many it stands for" and "it or they counts the list": "it" or "they" follows the number of processes
  /// the words name. git and git-remote-https are two processes under one name: "git (2) … they end", never "git … they end". One process is "it", also when a list names it
  /// twice. The same in the hold's words, the paused words and Continue's.
  func testTheCLIsOwnWordsSayItOrTheyByTheProcessesTheyName() {
    let git = ProtectedOperation(kind: .process, name: "git", pid: 93_781, parent: root)
    let remote = ProtectedOperation(kind: .process, name: "git-remote-https", pid: 93_782, parent: 93_781)
    let python = ProtectedOperation(kind: .process, name: "Python", pid: 93_783, parent: root, cliOwn: .hook)

    XCTAssertEqual(RotationWait.cliHelpersRunning([git, remote]).description, "Your CLI is still running git (2). Corc rotates once they end.")
    XCTAssertEqual(RotationWait.cliHelpersRunning([git]).description, "Your CLI is still running git. Corc rotates once it ends.")
    XCTAssertEqual(
      RotationWait.cliHelpersRunning([python, python]).description,
      "Your CLI is still running Python. Corc rotates once it ends. Rotate Anyway goes on now and ends it with this session.")
    XCTAssertEqual(
      RotationWait.cliHelpersKeepRunning([git, remote]).description,
      "Your CLI kept running git (2) past Corc's wait, so rotation is paused. Click Try Again when they end.")
    XCTAssertEqual(RotationStatus(phase: .nominal, continueHeldBy: [python, python]).continueHoldWords, "Your CLI is still running Python. Corc sends Continue once it ends.")
    XCTAssertEqual(
      RotationStatus(phase: .nominal, continueHeldBy: [git, remote]).continueHoldWords, "Your CLI is still running git (2). Corc sends Continue once they end.")
  }

  // MARK: lane-mark15 L1c (headed-mark6 R2): the wait at the switch says what it waits for, with Cancel

  /// ⟲ headed-mark6 R2, mutants "the switch's wait shows nothing" and "Cancel there drops the handoff": a `git` the passed hook b started during spinningUp runs at the switch.
  /// Within a tick, the run says what it waits for there ("… before the switch. Your keys go nowhere until it finishes."), in its locked pane. Cancel ends the run, unlocks the
  /// pane, and keeps the handoff the agent wrote: the owner's next Rotate Now types no second handoff request.
  func testTheSwitchsWaitSaysWhatItWaitsForAndCancelKeepsTheHandoff() async throws {
    let fixture = try await RotationFixture.make()
    let git = ProtectedOperation(kind: .process, name: "git", pid: 93_761, parent: 93_760, startMicroseconds: 85)
    await fixture.control.queueHelperScans([[]] + Array(repeating: [git], count: 20))
    await fixture.coordinator.observe(fixture.observation(fraction: 0.85, owner: .rotateNow))

    var shown: RotationStatus?
    for _ in 0..<300 {
      let status = await fixture.coordinator.status
      if status.runWait != nil { shown = status; break }
      try await Task.sleep(nanoseconds: 10_000_000)
    }
    let waiting = try XCTUnwrap(shown, "the switch's wait never said what it waits for")
    XCTAssertEqual(waiting.phase, .paused)
    XCTAssertEqual(waiting.runWait, RotationRunWait(step: .cutover, processes: [git]))
    XCTAssertEqual(waiting.runWait?.description, "Waiting for your CLI to finish git before the switch. Your keys go nowhere until it finishes.")
    await fixture.coordinator.command(.cancel)
    let cancelled = await fixture.runEnd()
    await expectEqual(await fixture.coordinator.lastRollback, .cancelled)
    XCTAssertNil(cancelled?.runWait)
    await expectEqual(await fixture.log.contains("unlock#1"), true, "Cancel left the pane locked")
    await expectEqual(await fixture.log.contains("end#1"), false)

    await fixture.control.queueHelperScans([])
    await fixture.coordinator.command(.rotateNow)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.85))
    let rotated = await fixture.runEnd()
    XCTAssertEqual(rotated?.phase, .rotated, "\(String(describing: rotated?.lastRollback))")
    await expectEqual(await fixture.log.count(prefix: "write#1"), 1, "Cancel at the switch dropped the written handoff")
  }

  /// Cancel at the switch's wait (a `git` held it), with the handoff written once.
  private func cancelAtTheSwitch(_ fixture: RotationFixture) async throws {
    let git = ProtectedOperation(kind: .process, name: "git", pid: 93_771, parent: 93_760, startMicroseconds: 86)
    await fixture.control.queueHelperScans([[]] + Array(repeating: [git], count: 20))
    await fixture.coordinator.observe(fixture.observation(fraction: 0.85, owner: .rotateNow))
    for _ in 0..<300 {
      if await fixture.coordinator.status.runWait != nil { break }
      try await Task.sleep(nanoseconds: 10_000_000)
    }
    await fixture.coordinator.command(.cancel)
    _ = await fixture.runEnd()
    await expectEqual(await fixture.coordinator.lastRollback, .cancelled)
  }

  /// A Rotate Now after the Cancel, and what the run does: how many handoff requests were typed in all.
  private func rotateNowAfterCancel(_ fixture: RotationFixture) async -> (RotationStatus?, Int) {
    await fixture.control.queueHelperScans([])
    await fixture.coordinator.command(.rotateNow)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.85))
    let rotated = await fixture.runEnd()
    return (rotated, await fixture.log.count(prefix: "write#1"))
  }

  /// ⟲ lane-mark17 item 2 (headed-mark8 R3), mutant "an observation with no rotation due drops the handoff Cancel kept": between Cancel and the next Rotate Now the owner's session is
  /// observed every second, below the mark, with no request. That look ended the episode and dropped the handoff, so the next run typed a second request. Found: the "no rotation
  /// is due" branch of `observe`, not the idle Notification (it is no activity: `saysNothingOfTheMainChain`).
  func testCancelAtTheSwitchKeepsTheHandoffThroughObservationsBelowTheMark() async throws {
    let fixture = try await RotationFixture.make()
    try await cancelAtTheSwitch(fixture)
    for _ in 0..<3 { await fixture.coordinator.observe(fixture.observation(fraction: 0.5)) }
    let (rotated, writes) = await rotateNowAfterCancel(fixture)
    XCTAssertEqual(rotated?.phase, .rotated, "\(String(describing: rotated?.lastRollback))")
    XCTAssertEqual(writes, 1, "a second handoff request was typed")
  }

  /// ⟲ lane-mark17 item 2, controls: a turn of the agent after Cancel, or the owner's keys, makes the kept handoff stale, so the next run asks again.
  func testAnAgentTurnOrAKeyAfterCancelMakesTheKeptHandoffStale() async throws {
    for (name, act) in [
      ("a turn", { (f: RotationFixture) in await f.coordinator.activity(.turnStarted(prompt: "go on"), of: f.first) }),
      ("a key", { (f: RotationFixture) in await f.coordinator.activity(.userInput, of: f.first) }),
    ] {
      let fixture = try await RotationFixture.make()
      try await cancelAtTheSwitch(fixture)
      await act(fixture)
      await fixture.coordinator.observe(fixture.observation(fraction: 0.5))
      let (rotated, writes) = await rotateNowAfterCancel(fixture)
      XCTAssertEqual(rotated?.phase, .rotated, "\(name): \(String(describing: rotated?.lastRollback))")
      XCTAssertEqual(writes, 2, "\(name) after Cancel left a stale handoff in use")
    }
  }

  /// ⟲ headed-mark5's FIX (words, with item 5), mutant "the note names only what the mark stopped": Rotate Now below the mark holds on the owner's Notification hook; Rotate Anyway
  /// passes it, and retire ends it with the old session. The Done banner says so: "Rotated. Corc stopped Python." The kickoff never names it: it is the owner's hook, not the agent's
  /// to start again.
  func testTheNoteNamesAPassedHookRetireEndedAndTheKickoffNeverDoes() async throws {
    let fixture = try await RotationFixture.make()
    let hook = ProtectedOperation(kind: .process, name: "Python", pid: 93_721, parent: root, cliOwn: .hook, startMicroseconds: 75)
    await fixture.control.queueHelperScans(Array(repeating: [hook], count: helperWaits + 2))
    let (clock, waits) = (fixture.clock, helperWaits)
    async let made: Int = clock.advanceEachWait(by: RotationCoordinator.helperLookPoll, times: waits)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.5, owner: .rotateNow))
    let held = await fixture.runEnd()
    _ = await made
    XCTAssertEqual(held?.wait, .cliHelpersRunning([hook]), "\(String(describing: held?.lastRollback))")
    await fixture.coordinator.observe(fixture.observation(fraction: 0.5, cliHelpers: [hook]))
    await fixture.coordinator.rotateAnyway(RotateAnywayClick(wait: .cliHelpersRunning([hook])))

    await fixture.control.queueHelperScans(Array(repeating: [hook], count: 10))
    await fixture.coordinator.observe(fixture.observation(fraction: 0.5, cliHelpers: [hook]))
    let rotated = await fixture.runEnd()

    XCTAssertEqual(rotated?.phase, .rotated, "\(String(describing: rotated?.lastRollback))")
    XCTAssertEqual(rotated?.stoppedNote, "Rotated. Corc stopped Python.")
    let kickoff = try await unwrap(await fixture.launcher.lastKickoff)
    XCTAssertFalse(kickoff.contains("Python"), kickoff)
  }

  /// A plain rotation's log, the same on the code before this change (f97d6c59) with the same fixture, below and at the mark.
  private static let plainLog = [
    "journal:generationStarted", "journal:processAttached", "draft#1", "journal:phase.reason.context", "journal:phase.requestingHandoff",
    "hold#1", "write#1", "turn#1", "journal:generationStarted", "journal:phase.spinningUp", "launch#2", "journal:processAttached",
    "journal:conversationBound", "journal:phase.seeding", "journal:phase.awaitingReady", "journal:phase.paused", "lock#1", "draft#1",
    "scan#1", "scan#1", "turn#1", "journal:cutoverWon", "messages.cutoverWon", "adopt#2", "end#1", "journal:retired.1", "write#2",
  ]
}
