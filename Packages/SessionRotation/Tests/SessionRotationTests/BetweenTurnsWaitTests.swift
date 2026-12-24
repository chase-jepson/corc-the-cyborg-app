import AgentStateCore
import Foundation
import XCTest
@testable import SessionRotation

/// lane-mark9 item 2 (review-mark3 F3; reverses lane-mark8's step 7 wait): what the CLI started between the agent's turns is its own, not a hook, and held as a hook is. It is a
/// server the CLI restarted, an updater, or an owner's hook Corc has no stamp for. No look names it as the agent's work and the mark never stops it. A run waits for it in the
/// wait for the CLI's own, then goes back named in the hook's words, ending nothing, and the safe point holds while it runs. Only Rotate Anyway ends it. Before, it was waited for a
/// minute, then the run went on and retire ended it with the old session, at any percent and with no click.
final class BetweenTurnsWaitTests: XCTestCase {
  private let root: Int32 = 92_000
  private var server: ProtectedOperation { ProtectedOperation(kind: .process, name: "node", pid: 94_100, parent: root, cliOwn: .betweenTurns) }
  private var hook: ProtectedOperation { ProtectedOperation(kind: .process, name: "terminal-notifier", pid: 93_001, parent: root, cliOwn: .hook) }
  private var git: ProtectedOperation { ProtectedOperation(kind: .process, name: "git", pid: 94_101, parent: 94_100, cliOwn: nil) }

  /// The looks a run takes over its whole wait for the CLI's own: one per `helperLookPoll`.
  private var helperWaits: Int { Int(RotationCoordinator.helperWaitLimit / RotationCoordinator.helperLookPoll) }

  /// One run over `helpers`, each answered in order, then none. The clock moves on one `helperLookPoll` at each of `waits` waits.
  private func run(_ fixture: RotationFixture, fraction: Double, helpers: [[ProtectedOperation]], waits: Int) async -> RotationStatus? {
    await fixture.control.queueHelperScans(helpers)
    let clock = fixture.clock
    async let made = clock.advanceEachWait(by: RotationCoordinator.helperLookPoll, times: waits)
    await fixture.coordinator.observe(fixture.observation(fraction: fraction))
    let ended = await fixture.runEnd()
    let took = await made
    XCTAssertEqual(took, waits, "the waits the run took")
    return ended
  }

  /// ⟲ Mutant "a server between turns goes on after its minute" (lane-mark8's step 7): a server the CLI restarted between turns that never ends. The run waits for it as for a hook,
  /// before the launch, then goes back to its banner, which names it in the hook's words. Nothing ends: no launch, no switch, no retire. Below the mark and at it.
  func testAServerFromBetweenTurnsIsHeldAsAHookAndNeverEnded() async throws {
    for fraction in [0.85, 0.95] {
      let fixture = try await RotationFixture.make()
      let started = fixture.clock.now()

      let ended = await run(fixture, fraction: fraction, helpers: Array(repeating: [server], count: helperWaits + 5), waits: helperWaits)

      let note = "\(fraction)"
      XCTAssertEqual(ended?.phase, .awaitingSafePoint, note)
      XCTAssertEqual(ended?.wait, .cliHelpersRunning([server]), note)
      XCTAssertEqual(ended?.wait?.description, "Your CLI is still running node. Corc rotates once it ends. Rotate Anyway goes on now and ends it with this session.", note)
      await expectEqual(await fixture.coordinator.lastRollback, .cliHelpersStillRunning([server]), note)
      XCTAssertEqual(fixture.clock.now().timeIntervalSince(started), RotationCoordinator.helperWaitLimit, accuracy: 0.001, note)
      await expectEqual(await fixture.log.contains("launch#2"), false, "a fresh session for a run that went back: \(note)")
      await expectEqual(await fixture.log.contains("end#1"), false, note)
      await expectEqual(await fixture.control.endedProcesses, [], note)
      XCTAssertNil(ended?.stoppedNote, note)
    }
  }

  /// ⟲ Mutant "no hold at the safe point for it": after the run went back for the server, the safe point holds while the tick's scan still lists it, at the mark too: no new handoff
  /// request. Rotate Anyway, the owner's own click, passes it: the next run goes on while it still runs, and retire may end it then.
  func testTheSafePointHoldsWhileItRunsAndOnlyRotateAnywayPassesIt() async throws {
    let fixture = try await RotationFixture.make()
    _ = await run(fixture, fraction: 0.95, helpers: Array(repeating: [server], count: helperWaits + 5), waits: helperWaits)

    await fixture.control.queueHelperScans([])
    let held = await fixture.coordinator.observe(fixture.observation(fraction: 0.95, cliHelpers: [server]))
    XCTAssertEqual(held.phase, .awaitingSafePoint)
    XCTAssertEqual(held.wait, .cliHelpersRunning([server]))
    await expectEqual(await fixture.log.count(prefix: "write#1"), 1, "a new handoff request while the server ran")

    await fixture.coordinator.command(.rotateAnyway)
    await fixture.control.queueHelperScans([[server], [server]])
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95, cliHelpers: [server]))
    let ended = await fixture.runEnd()
    XCTAssertEqual(ended?.phase, .rotated, "\(String(describing: ended?.lastRollback))")
    await expectEqual(await fixture.log.contains("end#1"), true)
  }

  /// ⟲ lane-mark11 item 3 (review-mark3 S2), mutant "it holds only after a run went back": the tick's scan lists a server the CLI restarted between turns as the safe point is read.
  /// It holds the safe point before any request, as the agent's work does: Rotate Now starts no run and types nothing, for ticks, below the mark and at it, in the hook's words with
  /// Rotate Anyway. Before, the run typed its request, spent the handoff turn, waited 5 minutes, then went back. Rotate Anyway passes it: the run goes, and retire ends it with the
  /// old session. A hook the scan lists holds nothing here: the Stop phase's wait is the run's.
  func testAServerFromBetweenTurnsHoldsBeforeTheRequest() async throws {
    for fraction in [0.5, 0.95] {
      let fixture = try await RotationFixture.make()
      // The tick listed it before: two sightings 2 s apart (lane-mark12 item 12).
      await fixture.coordinator.observe(fixture.observation(fraction: 0.2, cliHelpers: [server, hook]))
      fixture.clock.advance(by: ProtectedOperation.heldAfter)
      await fixture.coordinator.command(.rotateNow)
      let note = "\(fraction)"
      for _ in 0..<3 {
        let held = await fixture.coordinator.observe(fixture.observation(fraction: fraction, cliHelpers: [server, hook]))
        XCTAssertEqual(held.phase, .awaitingSafePoint, note)
        XCTAssertEqual(held.wait, .cliHelpersRunning([server]), note)
        XCTAssertEqual(held.wait?.description, "Your CLI is still running node. Corc rotates once it ends. Rotate Anyway goes on now and ends it with this session.", note)
      }
      await expectEqual(await fixture.log.count(prefix: "write#"), 0, "a handoff request typed while the server ran: \(note)")
      await expectEqual(await fixture.log.contains("launch#2"), false, note)

      await fixture.coordinator.command(.rotateAnyway)
      await fixture.control.queueHelperScans([])
      await fixture.coordinator.observe(fixture.observation(fraction: fraction, cliHelpers: [server]))
      let ended = await fixture.runEnd()
      XCTAssertEqual(ended?.phase, .rotated, "\(note): \(String(describing: ended?.lastRollback))")
      await expectEqual(await fixture.log.contains("end#1"), true, note)
    }
  }

  /// ⟲ lane-mark12 item 12 (lane-mark11 F2, a one-tick stall), mutant "one sighting holds": a status line's `sh`, which the CLI runs between turns, caught by one tick holds
  /// nothing: Rotate Now goes, as the agent's work held only on two sightings 2 s apart. Seen again 2 s on, a server holds before the request.
  func testAProcessFromBetweenTurnsSeenOnceHoldsNothing() async throws {
    let fixture = try await RotationFixture.make()
    let statusLine = ProtectedOperation(kind: .process, name: "sh", pid: 94_300, parent: root, cliOwn: .betweenTurns, startMicroseconds: 7)
    await fixture.coordinator.command(.rotateNow)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.5, cliHelpers: [statusLine]))
    let ended = await fixture.runEnd()
    XCTAssertEqual(ended?.phase, .rotated, "\(String(describing: ended?.lastRollback))")

    let second = try await RotationFixture.make()
    await second.coordinator.observe(second.observation(fraction: 0.2, cliHelpers: [server]))
    second.clock.advance(by: ProtectedOperation.heldAfter)
    await second.coordinator.command(.rotateNow)
    let held = await second.coordinator.observe(second.observation(fraction: 0.5, cliHelpers: [server]))
    XCTAssertEqual(held.wait, .cliHelpersRunning([server]))
  }

  /// ⟲ Mutant "only a hook sends the run back": a hook and a server from between turns that both outlive the wait: the run goes back naming both, and both hold the safe point.
  func testAHookAndAServerGoBackTogether() async throws {
    let fixture = try await RotationFixture.make()

    let ended = await run(fixture, fraction: 0.85, helpers: Array(repeating: [hook, server], count: helperWaits + 5), waits: helperWaits)

    XCTAssertEqual(ended?.phase, .awaitingSafePoint)
    await expectEqual(await fixture.coordinator.lastRollback, .cliHelpersStillRunning([hook, server]))
    XCTAssertEqual(ended?.wait, .cliHelpersRunning([hook, server]))
    await expectEqual(await fixture.log.contains("end#1"), false)
  }

  /// ⟲ git holds as git, as always: a `git` under a server from between turns is waited for as that server is, the CLI's own (lane-mark14 L1: before, a minute, then the run went
  /// back as work that started during the handoff), then the run goes back naming both.
  func testGitUnderAServerFromBetweenTurnsStillHolds() async throws {
    let fixture = try await RotationFixture.make()

    let ended = await run(fixture, fraction: 0.85, helpers: Array(repeating: [server, git], count: helperWaits + 5), waits: helperWaits)

    XCTAssertEqual(ended?.phase, .awaitingSafePoint)
    await expectEqual(await fixture.coordinator.lastRollback, .cliHelpersStillRunning([server, git]))
    XCTAssertEqual(ended?.wait, .cliHelpersRunning([server, git]))
    await expectEqual(await fixture.log.contains("end#1"), false)
  }
}
