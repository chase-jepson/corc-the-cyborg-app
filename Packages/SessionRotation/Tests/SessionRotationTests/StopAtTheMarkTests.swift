import struct AgentSignalsCore.SessionDependents
import AgentStateCore
import Foundation
import SessionAllocation
import XCTest
@testable import SessionRotation

/// A background process stops at the 90 % mark (Chase, 2026-11-05: "Stop it at the 90 % mark"). When rotation runs on its own, Corc waits from 70 % to 90 % so a build or a test can finish. At 90 % it
/// stops the process, rotates, and tells the fresh session and the owner what it stopped. Below the mark, and on every click, nothing changes.
final class StopAtTheMarkTests: XCTestCase {
  private let build = ProtectedOperation(kind: .process, name: "npm", pid: 4242)
  private let server = ProtectedOperation(kind: .process, name: "node", pid: 5151)
  private let worker = ProtectedOperation(kind: .process, name: "worker", pid: 6161)
  private let git = ProtectedOperation(kind: .process, name: "git", pid: 7171)
  private let remote = ProtectedOperation(kind: .process, name: "git-remote-https", pid: 7272)
  private let lock = ProtectedOperation(kind: .gitIndexLock, name: "/private/tmp/repo/.git/index.lock")

  private func decide(
    _ fixture: RotationFixture, fraction: Double? = 0.95, protected: [ProtectedOperation], usage: UsagePressure? = nil, input: RotationInputState = .atPrompt,
    settings: RotationTrigger = RotationFixture.immediate, isOptedOut: Bool = false, episode: RotationEpisode = .none, guards: RotationGuards = .none, request: RotationPlan? = nil
  ) -> PolicyDecision {
    let observation = fixture.observation(fraction: fraction, input: input, protected: protected, usage: usage, settings: settings, isOptedOut: isOptedOut)
    return RotationTriggerPolicy().decide(PolicyInput(observation: observation, episode: episode, guards: guards, request: request, now: fixture.clock.now()))
  }

  private let contextPlan = RotationPlan(reason: .context, origin: .agentWritten, target: nil, initiator: .automatic)

  /// One run over `scans`, each answered in order; the clock moves on through each wait between looks, or each wait for git.
  private func runAtTheMark(
    _ fixture: RotationFixture, protected: [ProtectedOperation], scans: [[ProtectedOperation]], waits: Int = 0, waitsForGit: Int = 0
  ) async -> RotationStatus? {
    await fixture.control.queueBackgroundScans(scans)
    async let advances = fixture.clock.advanceEachWait(by: ProtectedOperation.heldAfter, times: waits)
    async let gitAdvances = fixture.clock.advanceEachWait(by: RotationCoordinator.gitLookPoll, times: waitsForGit)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95, protected: protected))
    let ended = await fixture.runEnd()
    let made = await advances
    let madeForGit = await gitAdvances
    XCTAssertEqual(made, waits)
    XCTAssertEqual(madeForGit, waitsForGit)
    return ended
  }

  private func continues(_ fixture: RotationFixture) async -> [String] {
    await fixture.control.writtenLines.filter { $0.contains("Continue with the next step from the handoff.") }
  }

  // MARK: What holds, in the policy

  /// ⟲ Mutant "the mark holds as before": at the mark on Automatic, a process no longer holds.
  func testAtTheMarkAProcessNoLongerHolds() async throws {
    let fixture = try await RotationFixture.make()
    XCTAssertEqual(decide(fixture, protected: [build, server]), .start(contextPlan, isForced: true))
  }

  /// Below the mark, it holds exactly as it did.
  func testBelowTheMarkAProcessStillHolds() async throws {
    let fixture = try await RotationFixture.make()
    XCTAssertEqual(
      decide(fixture, fraction: 0.89, protected: [build]),
      .waiting(phase: .awaitingSafePoint, plan: contextPlan, wait: .backgroundProcesses([build]), isForced: false))
  }

  /// ⟲ Mutant "only the context's own plan is the mark" (review-holds finding 4, probes P3, P3b). Any time rotation runs on its own: a usage move, at or near its limit, stops a process once the
  /// live reading is at or past the mark, and keeps its own target. Below the mark it holds as before. Not Now on a move near its limit holds only until the mark.
  func testAUsageMovePastTheMarkStopsAProcess() async throws {
    let fixture = try await RotationFixture.make()
    let target = RotationTarget(account: .claudeWork, model: RotationFixture.model)
    let limit = RotationPlan(reason: .usageLimit, origin: .commandOSBuilt, target: target, initiator: .automatic)
    XCTAssertEqual(decide(fixture, protected: [build], usage: .limit(target), input: .limitBlocked), .start(limit, isForced: true))
    XCTAssertEqual(
      decide(fixture, fraction: 0.85, protected: [build], usage: .limit(target), input: .limitBlocked),
      .waiting(phase: .awaitingSafePoint, plan: limit, wait: .backgroundProcesses([build]), isForced: true))
    XCTAssertEqual(
      decide(fixture, fraction: nil, protected: [build], usage: .limit(target), input: .limitBlocked),
      .waiting(phase: .awaitingSafePoint, plan: limit, wait: .backgroundProcesses([build]), isForced: true), "no reading, no mark")

    let near = RotationPlan(reason: .usageNear, origin: .agentWritten, target: target, initiator: .automatic)
    XCTAssertEqual(decide(fixture, protected: [build], usage: .near(target)), .start(near, isForced: true))
    XCTAssertEqual(
      decide(fixture, fraction: 0.85, protected: [build], usage: .near(target)),
      .waiting(phase: .awaitingSafePoint, plan: near, wait: .backgroundProcesses([build]), isForced: false))
    let notNow = RotationEpisode(isHeldByOwner: true)
    XCTAssertEqual(decide(fixture, protected: [], usage: .near(target), episode: notNow), .start(near, isForced: true), "Not Now ends at the mark")
    XCTAssertEqual(
      decide(fixture, fraction: 0.85, protected: [], usage: .near(target), episode: notNow),
      .waiting(phase: .pending, plan: near, wait: .heldByOwner, isForced: false), "Not Now holds below it")
  }

  /// ⟲ The run itself: a move for a usage limit past the mark stops npm and moves, to its own target, and says so as the mark does.
  func testAUsageLimitMoveRunsAtTheMark() async throws {
    let fixture = try await RotationFixture.make()
    let target = RotationTarget(account: .claudeWork, model: RotationFixture.model)
    await fixture.control.queueBackgroundScans([[build], [build], [build], [build]])
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95, input: .limitBlocked, protected: [build], usage: .limit(target)))
    let ended = await fixture.runEnd()
    XCTAssertEqual(ended?.phase, .rotated)
    await expectTrue(await fixture.log.contains("end#1"))
    XCTAssertEqual(ended?.stoppedNote, "Rotated at 95%. Corc stopped npm.")
    let request = try await unwrap(await fixture.launcher.requests.last)
    XCTAssertEqual(request.target, target)
  }

  /// A full context is forced too. It asks, on every setting, as it did.
  func testAFullContextStillAsks() async throws {
    let fixture = try await RotationFixture.make()
    let plan = RotationPlan(reason: .contextFull, origin: .commandOSBuilt, target: nil, initiator: .automatic)
    XCTAssertEqual(
      decide(fixture, protected: [build], input: .contextExhausted),
      .waiting(phase: .pending, plan: plan, wait: .askFirst, isForced: true))
  }

  /// ⟲ Mutant "a click stops it": below the mark Rotate Now still waits at the banner, with Rotate Anyway. At the mark it does as the mark does (`RotateNowAtTheMarkTests`).
  func testRotateNowBelowTheMarkDoesNotChange() async throws {
    let fixture = try await RotationFixture.make()
    let rotateNow = RotationPlan(reason: .owner, origin: .agentWritten, target: nil, initiator: .owner)
    XCTAssertEqual(
      decide(fixture, fraction: 0.89, protected: [build], request: rotateNow),
      .waiting(phase: .awaitingSafePoint, plan: rotateNow, wait: .backgroundProcesses([build]), isForced: false))
  }

  func testAskFirstOffAndDontRotateThisSessionDoNotChange() async throws {
    let fixture = try await RotationFixture.make()
    XCTAssertEqual(
      decide(fixture, protected: [build], settings: RotationTrigger(minimumNotice: 0, mode: .askFirst)),
      .waiting(phase: .pending, plan: contextPlan, wait: .askFirst, isForced: true))
    XCTAssertEqual(decide(fixture, protected: [build], settings: RotationTrigger(minimumNotice: 0, mode: .off)), .nominal)
    XCTAssertEqual(decide(fixture, protected: [build], isOptedOut: true), .nominal)
  }

  /// ⟲ Mutant "the notice goes": the mark still gives its notice first.
  func testTheMinimumNoticeStillComesFirst() async throws {
    let fixture = try await RotationFixture.make()
    let until = fixture.clock.now().addingTimeInterval(120)
    XCTAssertEqual(
      decide(fixture, protected: [build], settings: RotationTrigger(minimumNotice: 120)),
      .waiting(phase: .pending, plan: contextPlan, wait: .notice(until: until), isForced: true))
  }

  /// ⟲ Mutants "git stops too": Corc never stops git. The lock holds, a `git` process holds, and so does its helper. What else runs beside them isn't named, and waits for the run.
  func testGitStillHoldsAtTheMark() async throws {
    let fixture = try await RotationFixture.make()
    for (found, holds) in [([lock], [lock]), ([git], [git]), ([remote], [remote]), ([build, git, lock], [git, lock])] {
      XCTAssertEqual(
        decide(fixture, protected: found),
        .waiting(phase: .awaitingSafePoint, plan: contextPlan, wait: .backgroundProcesses(holds), isForced: true), "\(found)")
    }
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95, protected: [build, lock]))
    await expectEqual(await fixture.control.writtenLines, [], "typed the handoff request with git's index lock held")
  }

  /// A process Corc has no pid for can't be passed, by a click or at the mark.
  func testAProcessWithNoPidStillHolds() async throws {
    let fixture = try await RotationFixture.make()
    let unknown = ProtectedOperation(kind: .process, name: "tool")
    XCTAssertEqual(
      decide(fixture, protected: [unknown]),
      .waiting(phase: .awaitingSafePoint, plan: contextPlan, wait: .backgroundProcesses([unknown]), isForced: true))
  }

  // MARK: The crossing

  /// ⟲ Mutant "a wait stays a wait": a run already waiting at 85 % for a named process acts when a reading crosses 90 %. Claude and Codex alike.
  func testAWaitAt85ActsWhenAReadingCrossesTheMark() async throws {
    for account in [Subscription.claudePersonal, .codexPersonal] {
      let fixture = try await RotationFixture.make(account: account)
      let waiting = await fixture.coordinator.observe(fixture.observation(fraction: 0.85, protected: [build]))
      XCTAssertEqual(waiting.wait, .backgroundProcesses([build]), "\(account): it waits below the mark")
      await expectEqual(await fixture.control.writtenLines, [])

      await fixture.control.queueBackgroundScans([[build], [build], [build], [build]])
      await fixture.coordinator.observe(fixture.observation(fraction: 0.90, protected: [build]))
      let ended = await fixture.runEnd()

      XCTAssertEqual(ended?.phase, .rotated, "\(account)")
      await expectTrue(await fixture.log.contains("end#1"), "\(account): retire is what stops it")
      XCTAssertEqual(ended?.stoppedNote, "Rotated at 90%. Corc stopped npm.", "\(account)")
    }
  }

  /// Not Now and Cancel hold only until the mark, as they always did: the mark stops what they took the pass back from.
  func testNotNowHoldsOnlyUntilTheMark() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.coordinator.observe(fixture.observation(fraction: 0.85, protected: [build]))
    await fixture.coordinator.command(.notNow)
    let held = await fixture.coordinator.observe(fixture.observation(fraction: 0.85, protected: [build]))
    XCTAssertEqual(held.wait, .heldByOwner)

    await fixture.control.queueBackgroundScans([[build], [build], [build]])
    await fixture.coordinator.observe(fixture.observation(fraction: 0.90, protected: [build]))
    let ended = await fixture.runEnd()
    XCTAssertEqual(ended?.phase, .rotated)
  }

  /// ⟲ Mutant "the pause outlives the crossing": two rollbacks below the mark paused the run for Try Again, and Q124 still holds there. A reading past the mark goes on: it stops what keeps starting.
  func testThePauseForProcessesThatKeepStartingEndsAtTheMark() async throws {
    let fixture = try await RotationFixture.make()
    let keeps = RotationGuards(goalRollbacks: 2, ownHoldWords: .processesKeepStarting([worker]))
    XCTAssertEqual(
      decide(fixture, fraction: 0.85, protected: [], guards: keeps),
      .waiting(phase: .pending, plan: contextPlan, wait: .processesKeepStarting([worker]), isForced: false), "Q124 below the mark")
    XCTAssertEqual(decide(fixture, protected: [worker], guards: keeps), .start(contextPlan, isForced: true))
  }

  /// ⟲ Mutant "every retry hold passes": only that hold, and only for what the mark may stop. Git's, and a session's own turns, hold on. A pending Rotate Now passes the same hold the mark passes,
  /// and holds where it holds (review-holds round 2, probe P11; `RotateNowAtTheMarkTests`).
  func testNoOtherPauseEndsAtTheMark() async throws {
    let fixture = try await RotationFixture.make()
    let gitKeeps = RotationGuards(goalRollbacks: 2, ownHoldWords: .processesKeepStarting([git]))
    XCTAssertEqual(
      decide(fixture, protected: [], guards: gitKeeps),
      .waiting(phase: .pending, plan: contextPlan, wait: .processesKeepStarting([git]), isForced: true))
    let turns = RotationGuards(goalRollbacks: 2, isLastOwnTurnABackgroundTask: true)
    XCTAssertEqual(
      decide(fixture, protected: [], guards: turns),
      .waiting(phase: .pending, plan: contextPlan, wait: .backgroundTasksKeepWorking, isForced: true))
    let mine = RotationPlan(reason: .owner, origin: .agentWritten, target: nil, initiator: .owner)
    let keeps = RotationGuards(goalRollbacks: 2, ownHoldWords: .processesKeepStarting([worker]))
    XCTAssertEqual(decide(fixture, protected: [], guards: keeps, request: mine), .start(mine, isForced: false), "Rotate Now passes what the mark passes")
    XCTAssertEqual(
      decide(fixture, protected: [], guards: gitKeeps, request: mine),
      .waiting(phase: .pending, plan: mine, wait: .processesKeepStarting([git]), isForced: false), "Rotate Now holds for git's")
    XCTAssertEqual(
      decide(fixture, protected: [], guards: turns, request: mine),
      .waiting(phase: .pending, plan: mine, wait: .backgroundTasksKeepWorking, isForced: false), "and for its own turns")
  }

  /// ⟲ Mutant "one stoppable process passes the pause" (review-holds finding 7, probe P10: `allSatisfy` → `contains(where:)` survived every suite). Processes that keep starting, a worker and git
  /// together, still pause at the mark: it never passes for the git.
  func testAMixedPauseWithGitHoldsAtTheMark() async throws {
    let fixture = try await RotationFixture.make()
    let keeps = RotationGuards(goalRollbacks: 2, ownHoldWords: .processesKeepStarting([worker, git]))
    XCTAssertEqual(
      decide(fixture, protected: [], guards: keeps),
      .waiting(phase: .pending, plan: contextPlan, wait: .processesKeepStarting([worker, git]), isForced: true))
  }

  /// ⟲ Dependents are not this ruling: a teammate or a sub-agent still asks at the mark.
  func testASubAgentStillAsksAtTheMark() async throws {
    let fixture = try await RotationFixture.make()
    let status = await fixture.coordinator.observe(fixture.observation(fraction: 0.95, protected: [build], dependents: .init(subAgents: 1)))
    XCTAssertEqual(status.wait, .subAgentsRunning(.init(subAgents: 1)))
    await expectEqual(await fixture.control.writtenLines, [])
  }

  // MARK: A process that starts late

  /// ⟲ Mutants "a late process stops too", "a late process rolls back at once" (headed-89 U6). What a look at the switch finds that started after the handoff request is waited for, never stopped:
  /// the run goes on once it has ended. No rollback, so the two rollbacks that pause a run never come, and the owner's line claims nothing.
  func testAProcessALateLookFindsIsWaitedForNotStopped() async throws {
    let fixture = try await RotationFixture.make()
    // A run that began with nothing to stop takes no look before the kickoff. The second look at the switch holds it for 2 s, and it ends 2 s later.
    let ended = await runAtTheMark(fixture, protected: [], scans: [[], [worker], [worker], []], waits: 2)

    XCTAssertEqual(ended?.phase, .rotated)
    XCTAssertNil(ended?.lastRollback)
    let entries = await fixture.log.entries
    XCTAssertEqual(entries.filter { $0 == "scan#1" }.count, 4, "\(entries)")
    let gone = try XCTUnwrap(entries.lastIndex(of: "scan#1"))
    let end = try XCTUnwrap(entries.firstIndex(of: "end#1"), "\(entries)")
    XCTAssertLessThan(gone, end, "ended the old session while the late process still ran")
    await expectEqual(await fixture.launcher.requests.count, 1, "no second fresh session")
    XCTAssertNil(ended?.stoppedNote, "claimed a process that started late")
    await expectEqual(await fixture.coordinator.guards.goalRollbacks, 0)
  }

  /// ⟲ Mutant "the pass outlives the settings" (review-holds finding 3, probe P6). Off, Ask first or Don't Rotate This Session, set while a mark run is under way, ends its pass at the next look: the
  /// process holds, and the run goes back to its banner, as below the mark. Nothing ends, and no fresh session is spent.
  func testOffAskFirstOrTheOptOutMidRunEndsTheMarksPass() async throws {
    let changes: [(String, RotationTrigger, Bool)] = [
      ("Off", RotationTrigger(minimumNotice: 0, mode: .off), false),
      ("Ask first", RotationTrigger(minimumNotice: 0, mode: .askFirst), false),
      ("Don't Rotate This Session", RotationFixture.immediate, true),
    ]
    for (name, settings, isOptedOut) in changes {
      let fixture = try await RotationFixture.make()
      let coordinator = fixture.coordinator
      let changed = fixture.observation(fraction: 0.95, protected: [build], settings: settings, isOptedOut: isOptedOut)
      await fixture.control.setOnScan(1) { await coordinator.observe(changed) }
      let ended = await runAtTheMark(fixture, protected: [build], scans: [[build], [build], [build]], waits: 1)
      XCTAssertEqual(ended?.wait, .backgroundProcesses([build]), name)
      XCTAssertNil(ended?.stoppedNote, name)
      await expectEqual(await fixture.log.contains("end#1"), false, name)
      await expectEqual(await fixture.launcher.requests.count, 0, name)
    }
  }

  /// The same, below the mark: it goes back to its banner, as Q124 says.
  func testBelowTheMarkALateProcessStillGoesBack() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.control.queueBackgroundScans([[worker], [worker]])
    async let advanced = fixture.clock.advanceWhenSleeping(by: ProtectedOperation.heldAfter)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.85))
    let ended = await fixture.runEnd()
    _ = await advanced
    XCTAssertEqual(ended?.wait, .backgroundProcesses([worker]))
    await expectEqual(await fixture.log.contains("end#1"), false)
    XCTAssertNil(ended?.stoppedNote)
  }

  /// ⟲ Mutant "the last look stops git": a late git goes back to the banner, and nothing ends.
  func testALateGitStillGoesBack() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.control.queueBackgroundScans([[], [git], [git]])
    async let advanced = fixture.clock.advanceWhenSleeping(by: ProtectedOperation.heldAfter)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
    let ended = await fixture.runEnd()
    _ = await advanced
    XCTAssertEqual(ended?.wait, .backgroundProcesses([git]))
    await expectEqual(await fixture.log.contains("end#1"), false)
    await expectEqual(await fixture.log.contains("journal:cutoverWon"), false)
  }

  /// ⟲ Mutant "the mark's list passes by pid" (review-holds finding 5, probe P2): a shell the mark passed that exec'd into `git` keeps its pid, and git holds. Nothing ends, and the banner names git.
  func testAPassedPidThatBecameGitHolds() async throws {
    let fixture = try await RotationFixture.make()
    let shell = ProtectedOperation(kind: .process, name: "bash", pid: 4242)
    let execd = ProtectedOperation(kind: .process, name: "git", pid: 4242)
    let ended = await runAtTheMark(fixture, protected: [shell], scans: [[execd], [execd], [execd], [execd]], waits: 1)
    XCTAssertEqual(ended?.wait, .backgroundProcesses([execd]))
    XCTAssertNil(ended?.stoppedNote)
    await expectEqual(await fixture.log.contains("end#1"), false)
    await expectEqual(await fixture.log.contains("journal:cutoverWon"), false)
  }

  /// ⟲ Mutant "no look for git before the switch" (review-holds finding 5b): a process the mark passed starts git after the last look. The run waits for git, and switches only once it has ended,
  /// so retire never ends it. The owner's line still says what the mark stopped.
  func testGitStartedAfterTheLastLookIsWaitedFor() async throws {
    let fixture = try await RotationFixture.make()
    // The kickoff's look and the two at the cutover see npm. The look for git sees git twice, then npm alone.
    await fixture.control.queueBackgroundScans([[build], [build], [build], [build, git], [build, git], [build]])
    async let advances = fixture.clock.advanceEachWait(by: RotationCoordinator.gitLookPoll, times: 2)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95, protected: [build]))
    let ended = await fixture.runEnd()
    let made = await advances
    XCTAssertEqual(made, 2, "two waits for git")
    XCTAssertEqual(ended?.phase, .rotated)
    XCTAssertEqual(ended?.stoppedNote, "Rotated at 95%. Corc stopped npm.")
    let entries = await fixture.log.entries
    XCTAssertEqual(entries.filter { $0 == "scan#1" }.count, 6, "\(entries)")
    let lastLook = try XCTUnwrap(entries.lastIndex(of: "scan#1"))
    let end = try XCTUnwrap(entries.firstIndex(of: "end#1"), "\(entries)")
    XCTAssertLessThan(lastLook, end, "ended before the look that found git gone")
  }

  /// A `git` a hook of the CLI's own runs, born after the run's last look at what the CLI started for itself (review-mark F8).
  private let hooksGit = ProtectedOperation(kind: .process, name: "git", pid: 7373, parent: 93_001)

  /// ⟲ lane-mark6 item 4, mutant "the look for git sees the agent's work only": a hook's `git` born after the wait for the CLI's own looked its last. The look for git finds it on one
  /// sighting, and the run waits for it: it switches only once that git has ended, so retire never ends it.
  func testTheCLIsOwnGitBornAfterItsLastLookIsWaitedFor() async throws {
    let fixture = try await RotationFixture.make()
    // Before the launch and at the switch, no helper; then the look for git finds the hook's git twice, then none.
    await fixture.control.queueHelperScans([[], [], [hooksGit], [hooksGit], []])
    await fixture.control.queueBackgroundScans(Array(repeating: [build], count: 6))
    async let advances = fixture.clock.advanceEachWait(by: RotationCoordinator.gitLookPoll, times: 2)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95, protected: [build]))
    let ended = await fixture.runEnd()
    let made = await advances

    XCTAssertEqual(made, 2, "two waits for git")
    XCTAssertEqual(ended?.phase, .rotated, "\(String(describing: ended?.lastRollback))")
    XCTAssertEqual(ended?.stoppedNote, "Rotated at 95%. Corc stopped npm.")
    let places = await fixture.control.helperLookPlaces
    let entries = await fixture.log.entries
    let end = try XCTUnwrap(entries.firstIndex(of: "end#1"), "\(entries)")
    XCTAssertEqual(places.count, 5, "\(places)")
    XCTAssertTrue(places.allSatisfy { $0 < end }, "ended before the look that found the hook's git gone: \(places), \(entries)")
  }

  /// ⟲ The same mutant: a hook's `git` that still runs after `gitWaitLimit` sends the run back to its banner, which names it as the CLI's own (lane-mark14 L1), and nothing ends.
  func testTheCLIsOwnGitThatStillRunsAtTheLastLookSendsTheRunBack() async throws {
    let fixture = try await RotationFixture.make()
    let polls = Int(RotationCoordinator.gitWaitLimit / RotationCoordinator.gitLookPoll)
    await fixture.control.queueHelperScans([[], []] + Array(repeating: [hooksGit], count: polls + 1))
    await fixture.control.queueBackgroundScans(Array(repeating: [build], count: polls + 4))
    async let advances = fixture.clock.advanceEachWait(by: RotationCoordinator.gitLookPoll, times: polls)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95, protected: [build]))
    let ended = await fixture.runEnd()
    let made = await advances

    XCTAssertEqual(made, polls)
    XCTAssertEqual(ended?.wait, .cliHelpersRunning([hooksGit]))
    await expectEqual(await fixture.coordinator.lastRollback, .cliHelpersStillRunning([hooksGit]))
    await expectEqual(await fixture.log.contains("end#1"), false)
    await expectEqual(await fixture.log.contains("journal:cutoverWon"), false)
  }

  /// ⟲ Mutant "git that keeps running is ended" (review-holds finding 5b): git that still runs after `gitWaitLimit` sends the run back to its banner, which names it. Nothing switches, and the old
  /// session doesn't end. Below the mark, and on a mark run that passed nothing, no such look comes: the looks are a plain rotation's.
  func testGitThatStillRunsSendsTheRunBack() async throws {
    let fixture = try await RotationFixture.make()
    let polls = Int(RotationCoordinator.gitWaitLimit / RotationCoordinator.gitLookPoll)
    await fixture.control.queueBackgroundScans([[build], [build], [build]] + Array(repeating: [build, git], count: polls + 1))
    async let advances = fixture.clock.advanceEachWait(by: RotationCoordinator.gitLookPoll, times: polls)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95, protected: [build]))
    let ended = await fixture.runEnd()
    let made = await advances
    XCTAssertEqual(made, polls)
    XCTAssertEqual(ended?.wait, .backgroundProcesses([git]))
    XCTAssertNil(ended?.stoppedNote)
    await expectEqual(await fixture.log.contains("end#1"), false)
    await expectEqual(await fixture.log.contains("journal:cutoverWon"), false)

    let below = try await RotationFixture.make()
    await below.coordinator.observe(below.observation(fraction: 0.85, protected: [build]))
    await below.coordinator.command(.rotateAnyway)
    await below.control.queueBackgroundScans([[build], [build], [build]])
    await below.coordinator.observe(below.observation(fraction: 0.85, protected: [build]))
    let rotated = await below.runEnd()
    XCTAssertEqual(rotated?.phase, .rotated, "Rotate Anyway's run below the mark is as it was")
    // No look for git below the mark. lane-mark15 item 3b: the kickoff's own look names what Rotate Anyway passed, then the cutover's two.
    await expectEqual(await below.log.count(prefix: "scan#"), 3)
  }

  /// ⟲ Mutant "the wait for git keeps the pass" (review-holds round 2). Off, Ask first or Don't Rotate This Session, set while the run waits for git, ends the mark's pass at the next look: npm
  /// still runs, so it holds, and the run goes back to its banner, as at the other looks. Nothing ends, and the owner's line claims nothing.
  func testOffAskFirstOrTheOptOutDuringTheWaitForGitRollsBack() async throws {
    let changes: [(String, RotationTrigger, Bool)] = [
      ("Off", RotationTrigger(minimumNotice: 0, mode: .off), false),
      ("Ask first", RotationTrigger(minimumNotice: 0, mode: .askFirst), false),
      ("Don't Rotate This Session", RotationFixture.immediate, true),
    ]
    for (name, settings, isOptedOut) in changes {
      let fixture = try await RotationFixture.make()
      let coordinator = fixture.coordinator
      let changed = fixture.observation(fraction: 0.95, protected: [build], settings: settings, isOptedOut: isOptedOut)
      // The kickoff's look and the two at the cutover see npm. The look for git sees git. The setting changes during the next look, which sees npm alone.
      await fixture.control.setOnScan(5) { await coordinator.observe(changed) }
      await fixture.control.queueBackgroundScans([[build], [build], [build], [build, git], [build]])
      async let advances = fixture.clock.advanceEachWait(by: RotationCoordinator.gitLookPoll, times: 1)
      await fixture.coordinator.observe(fixture.observation(fraction: 0.95, protected: [build]))
      let ended = await fixture.runEnd()
      let made = await advances
      XCTAssertEqual(made, 1, "\(name): one wait for git")
      XCTAssertEqual(ended?.wait, .backgroundProcesses([build]), name)
      XCTAssertNil(ended?.stoppedNote, name)
      await expectEqual(await fixture.log.contains("end#1"), false, name)
      await expectEqual(await fixture.log.contains("journal:cutoverWon"), false, name)
    }
  }

  /// ⟲ Mutants "no look at dependents after the wait for git", "no look at the turn after it" (review-holds round 2). The wait takes up to 10 s, so the looks it follows come again: a teammate a
  /// running teammate started during it sends the run back to the banner that names it, and so does a turn that started. Nothing ends.
  func testATeammateOrATurnBornDuringTheWaitForGitIsCaught() async throws {
    let teammate = SessionDependents(teammates: 1)
    let born = try await RotationFixture.make()
    // Looks at dependents: after the handoff turn, at the cutover, after the wait.
    await born.control.queueDependents([.none, .none, teammate])
    let caught = await runAtTheMark(born, protected: [build], scans: [[build], [build], [build], [build, git], [build]], waitsForGit: 1)
    XCTAssertEqual(caught?.wait, .subAgentsRunning(teammate))
    XCTAssertNil(caught?.stoppedNote)
    await expectEqual(await born.log.contains("end#1"), false, "retired with a teammate born during the wait")

    let turn = try await RotationFixture.make()
    await turn.control.queueTurnLooks([.settled, .settled, .turnRunning])
    let stopped = await runAtTheMark(turn, protected: [build], scans: [[build], [build], [build], [build, git], [build]], waitsForGit: 1)
    XCTAssertNil(stopped?.stoppedNote)
    await expectEqual(await turn.coordinator.lastRollback, .turnStillRunning)
    await expectEqual(await turn.log.contains("end#1"), false, "retired with a turn that started during the wait")
  }

  /// ⟲ Mutant "the look for git notes nothing" (review-holds round 3, R3-f). A build that runs `git describe` at its end: node and git both end during the wait for git, so the owner's line, which
  /// the kept Done holds until morning, claims nothing. One that still runs at the last look is still named.
  func testAProcessThatEndedDuringTheWaitForGitIsNotClaimed() async throws {
    let gone = try await RotationFixture.make()
    let ended = await runAtTheMark(gone, protected: [server], scans: [[server], [server], [server], [server, git], []], waitsForGit: 1)
    XCTAssertEqual(ended?.phase, .rotated)
    XCTAssertNil(ended?.stoppedNote, "claimed a process that ended by itself")

    let running = try await RotationFixture.make()
    let named = await runAtTheMark(running, protected: [build, server], scans: [[build, server], [build, server], [build, server], [build, server, git], [build]], waitsForGit: 1)
    XCTAssertEqual(named?.phase, .rotated)
    XCTAssertEqual(named?.stoppedNote, "Rotated at 95%. Corc stopped npm.")
  }

  /// ⟲ Mutant "the looks come again with no wait": a mark run whose look for git finds none looks at its dependents and its turn as it did, twice each.
  func testNoWaitForGitAddsNoLook() async throws {
    let fixture = try await RotationFixture.make()
    let ended = await runAtTheMark(fixture, protected: [build], scans: [[build], [build], [build], [build]])
    XCTAssertEqual(ended?.phase, .rotated)
    await expectEqual(await fixture.control.dependentLookCount, 2)
    await expectEqual(await fixture.control.lookMarks.count, 2)
  }

  /// A stuck look at the cutover still rolls back before anything is stopped unread.
  func testAStuckLookAtTheCutoverRollsBack() async throws {
    let fixture = try await RotationFixture.make()
    let gate = Beacon()
    await fixture.control.setScanGate(gate)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
    _ = await fixture.clock.advanceWhenSleeping(by: RotationCoordinator.processReadDeadline)
    let ended = await fixture.runEnd()
    gate.signal()
    XCTAssertEqual(ended?.lastRollback, .processesUnreadable)
    await expectEqual(await fixture.log.contains("end#1"), false)
    await expectEqual(await fixture.log.contains("journal:cutoverWon"), false)
  }

  /// ⟲ Mutant "the kickoff names what it passed" (review-holds finding 2, probe P1): a process gone by the kickoff's own look isn't named there, and the owner's line claims nothing of it.
  func testTheKickoffNamesOnlyWhatItsLookStillFinds() async throws {
    let fixture = try await RotationFixture.make()
    let ended = await runAtTheMark(fixture, protected: [build, server], scans: [[server], [server], [server], [server]])
    XCTAssertEqual(ended?.phase, .rotated)
    let kickoff = try await unwrap(await fixture.launcher.lastKickoff)
    XCTAssertTrue(kickoff.contains("background process was still running: node."), kickoff)
    XCTAssertEqual(ended?.stoppedNote, "Rotated at 95%. Corc stopped node.")

    let gone = try await RotationFixture.make()
    let none = await runAtTheMark(gone, protected: [build], scans: [[], [], []])
    XCTAssertEqual(none?.phase, .rotated)
    let plain = try await unwrap(await gone.launcher.lastKickoff)
    XCTAssertFalse(plain.contains("still running"), plain)
    XCTAssertNil(none?.stoppedNote)
  }

  /// ⟲ Mutants "an extra look on every mark run", "a stuck kickoff look rolls back" (review-holds finding 2: a new processesUnreadable route after a spent handoff turn). A mark run that named no
  /// process takes no look before the kickoff: its looks are a plain rotation's two. One that did, and whose look can't read, goes on and names what it has.
  func testTheKickoffLookIsOnlyForANamedProcessAndNeverRollsBack() async throws {
    let plain = try await RotationFixture.make()
    await plain.coordinator.observe(plain.observation(fraction: 0.95))
    let rotated = await plain.runEnd()
    XCTAssertEqual(rotated?.phase, .rotated)
    let looks = await plain.log.entries.filter { $0.hasPrefix("scan#") }.count
    XCTAssertEqual(looks, 2, "the two looks at the cutover, as below the mark")

    let fixture = try await RotationFixture.make()
    let gate = Beacon()
    await fixture.control.setScanGate(gate)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95, protected: [build]))
    _ = await fixture.clock.advanceWhenSleeping(by: RotationCoordinator.processReadDeadline)
    gate.signal()
    let ended = await fixture.runEnd()
    XCTAssertEqual(ended?.phase, .rotated, "\(String(describing: ended?.lastRollback))")
    let kickoff = try await unwrap(await fixture.launcher.lastKickoff)
    XCTAssertTrue(kickoff.contains("background process was still running: npm."), kickoff)
  }

  // MARK: The fresh session is told, whatever its STATUS

  /// ⟲ Mutant "only Continue tells it": every fresh session reads its kickoff, whatever the handoff's STATUS says, and no Continue goes on most of them.
  func testTheKickoffNamesWhatStopsInEveryStatus() async throws {
    for status in ["working", "waiting", "blocked", "done", "something else"] {
      let fixture = try await RotationFixture.make()
      fixture.turnEnds.setHandoff(.handoff(status: status))
      let ended = await runAtTheMark(fixture, protected: [build, server], scans: [[build, server], [build, server]])
      XCTAssertEqual(ended?.phase, .rotated, status)
      let kickoff = try await unwrap(await fixture.launcher.lastKickoff)
      XCTAssertTrue(kickoff.contains("background processes were still running: npm, node."), "\(status): \(kickoff)")
    }
  }

  /// ⟲ Mutants "the kickoff names a late process", "the kickoff's look stops it" (headed-89 U6). What started in the handoff turn is waited for at the kickoff's look, before the launch, and is
  /// never named: not in the kickoff, not on the owner's line. What the run began with is named, and nothing else is typed.
  func testAProcessBornInTheHandoffTurnIsWaitedForAndNeverNamed() async throws {
    let fixture = try await RotationFixture.make()
    let ended = await runAtTheMark(fixture, protected: [build], scans: [[build, worker], [build, worker], [build], [build], [build], [build]], waits: 2)
    XCTAssertEqual(ended?.phase, .rotated)
    let kickoff = try await unwrap(await fixture.launcher.lastKickoff)
    XCTAssertTrue(kickoff.contains("background process was still running: npm."), kickoff)
    XCTAssertFalse(kickoff.contains("worker"), kickoff)
    XCTAssertEqual(ended?.stoppedNote, "Rotated at 95%. Corc stopped npm.")
    let entries = await fixture.log.entries
    let launch = try XCTUnwrap(entries.firstIndex(of: "launch#2"), "\(entries)")
    XCTAssertEqual(entries[..<launch].filter { $0 == "scan#1" }.count, 3, "launched before the late process ended: \(entries)")
    await expectEqual(await continues(fixture), [RotationTemplates.continueLine(nonce: "AB00000000000003")], "the one plain Continue")
  }

  /// ⟲ Pins the handoff request (a longer one broke Claude's short panes), and every kickoff that stopped nothing.
  func testTheRequestAndAPlainKickoffDoNotChange() async throws {
    let fixture = try await RotationFixture.make()
    let ended = await runAtTheMark(fixture, protected: [build], scans: [[build], [build], [build]])
    XCTAssertEqual(ended?.phase, .rotated)
    let request = try await unwrap(await fixture.control.writtenLines.first)
    XCTAssertEqual(request, RotationTemplates.handoffRequest(nonce: "AB00000000000001"))

    let plain = try await RotationFixture.make()
    await plain.coordinator.observe(plain.observation(fraction: 0.95))
    _ = await plain.runEnd()
    let kickoff = try await unwrap(await plain.launcher.lastKickoff)
    XCTAssertFalse(kickoff.contains("background process"), kickoff)
  }

  /// ⟲ Mutant "the kickoff says Corc stops them" (review-holds finding 8). The kickoff goes before the switch, and the stop can still fail: an end that doesn't, an adopt refused. Its words hold
  /// either way, in two short sentences: the fresh session checks whether one still runs before it starts it again. Both failures send the same kickoff, and claim nothing to the owner.
  func testTheKickoffsStopWordsHoldIfTheStopFails() async throws {
    let words = "\n\nThe earlier session's background process was still running: npm. Corc tries to stop it when you take over. "
      + "Before you start it again, check only for this project's own processes (in /private/tmp/corc-project), and leave every other process alone."
    for failure in ["the end fails", "the adopt is refused"] {
      let fixture = try await RotationFixture.make()
      if failure == "the end fails" { await fixture.control.setEndsSucceed(false) } else { await fixture.launcher.setAdoptOutcome(.refused("no cell")) }
      let ended = await runAtTheMark(fixture, protected: [build], scans: [[build], [build], [build], [build]])
      let kickoff = try await unwrap(await fixture.launcher.lastKickoff)
      XCTAssertTrue(kickoff.hasSuffix(words), "\(failure): \(kickoff)")
      XCTAssertNil(ended?.stoppedNote, failure)
    }
  }

  /// ⟲ lane-mark15 item 3b (headed-mark6 R7b), mutant "the agent's work Rotate Anyway passed is never told": below the mark, the owner's Rotate Anyway passes npm, and retire ends
  /// it. The fresh session's kickoff names it in the mark's words, and so does the owner's line ("Rotated. Corc stopped npm."). Live, the fresh agent read its own handoff's "still
  /// running" and nothing said otherwise. One that retire never signalled (it ended by itself) is named on neither the kickoff's look nor the owner's line.
  func testRotateAnywayBelowTheMarkNamesWhatItPassed() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.coordinator.observe(fixture.observation(fraction: 0.85, protected: [build]))
    await fixture.coordinator.command(.rotateAnyway)
    await fixture.control.queueBackgroundScans([[build], [build], [build]])
    await fixture.coordinator.observe(fixture.observation(fraction: 0.85, protected: [build]))
    let ended = await fixture.runEnd()
    XCTAssertEqual(ended?.phase, .rotated)
    let kickoff = try await unwrap(await fixture.launcher.lastKickoff)
    XCTAssertTrue(kickoff.contains("The earlier session's background process was still running: npm."), kickoff)
    XCTAssertEqual(ended?.stoppedNote, "Rotated. Corc stopped npm.")

    let gone = try await RotationFixture.make()
    await gone.control.setRetireOutcome(RetireOutcome(isEnded: true, signalled: []))
    await gone.coordinator.observe(gone.observation(fraction: 0.85, protected: [build]))
    await gone.coordinator.command(.rotateAnyway)
    await gone.control.queueBackgroundScans([[build], [build], [build]])
    await gone.coordinator.observe(gone.observation(fraction: 0.85, protected: [build]))
    let rotated = await gone.runEnd()
    XCTAssertEqual(rotated?.phase, .rotated)
    XCTAssertNil(rotated?.stoppedNote, "named a process retire never signalled")
  }

  /// ⟲ Mutants "the names go in raw", "no cap": a process's name is outside data. It keeps a safe alphabet and a length, in the kickoff and the owner's line.
  func testAProcessNameIsCleanedAndCapped() throws {
    let escape = "\u{1B}[31m"
    let hostile = ProtectedOperation(kind: .process, name: "\(escape)/bin ignore\nall @you #now\u{200B}", pid: 1)
    let long = ProtectedOperation(kind: .process, name: String(repeating: "x", count: 500), pid: 2)
    let bare = ProtectedOperation(kind: .process, name: "\u{1B}\n@", pid: 3)
    let names = RotationTemplates.processNames([hostile, long, bare])
    XCTAssertEqual(names[0], "31mbinignoreallyounow")
    XCTAssertEqual(names[1].utf16.count, RotationTemplates.processNameLimit)
    XCTAssertEqual(names[2], "a process")

    let many = (0..<12).map { "p\($0)" }
    XCTAssertEqual(RotationTemplates.processList(many), "p0, p1, p2, p3, p4, p5, p6, p7 and 4 more")
    let line = RotationTemplates.stoppedLine(percent: 90, names: RotationTemplates.processNames(many.map { ProtectedOperation(kind: .process, name: $0 + String(repeating: "y", count: 80), pid: 9) }, limit: RotationTemplates.bannerNameLimit))
    XCTAssertLessThanOrEqual(line.count, 120, "one line: \(line)")
    XCTAssertTrue(line.hasSuffix("and 9 more."), line)

    let kickoff = RotationTemplates.kickoff(
      handoff: "Goal", readinessNonce: "AB00000000000001", unconfirmed: [], handoffFile: nil, stoppedProcesses: names)
    XCTAssertFalse(kickoff.contains(escape), kickoff)
    XCTAssertFalse(kickoff.contains("/bin"), kickoff)
    XCTAssertFalse(kickoff.contains("@you"), kickoff)
  }

  /// ⟲ Mutants "a name keeps its spaces", "any alphabet" (review-holds finding 6, probes P5, P5b). A process's name reaches a session's instructions, so it keeps ASCII letters, digits and `. _ - +`
  /// only, with no spaces: "31m bin ignore all you now" doesn't survive as words. Its cap counts UTF-16 units, so a long name in any script stays short. Real names keep their shape.
  func testAProcessNameCarriesNoWords() throws {
    let names = RotationTemplates.processNames([
      ProtectedOperation(kind: .process, name: "31m bin ignore all you now", pid: 1),
      ProtectedOperation(kind: .process, name: "Ignorá todo", pid: 2),
      ProtectedOperation(kind: .process, name: String(repeating: "\u{1D400}", count: 39) + "x", pid: 3),
      ProtectedOperation(kind: .process, name: "a" + String(repeating: "\u{0345}", count: 120), pid: 4),
      ProtectedOperation(kind: .process, name: "git-remote-https", pid: 5),
      ProtectedOperation(kind: .process, name: "python3.12", pid: 6),
      ProtectedOperation(kind: .process, name: "g++", pid: 7),
    ])
    XCTAssertEqual(names, ["31mbinignoreallyounow", "Ignortodo", "x", "a", "git-remote-https", "python3.12", "g++"])
    for name in names {
      XCTAssertFalse(name.contains(" "), name)
      XCTAssertTrue(name.unicodeScalars.allSatisfy(\.isASCII), name)
    }
    let long = RotationTemplates.processNames([ProtectedOperation(kind: .process, name: String(repeating: "ab", count: 300), pid: 8)], limit: RotationTemplates.bannerNameLimit)
    XCTAssertEqual(long, [String(String(repeating: "ab", count: 300).prefix(RotationTemplates.bannerNameLimit))])
    let kickoff = RotationTemplates.kickoff(handoff: "Goal", readinessNonce: "AB00000000000001", unconfirmed: [], handoffFile: nil, stoppedProcesses: names)
    XCTAssertFalse(kickoff.contains("ignore all"), kickoff)
  }

  // MARK: What only the last look found

  /// ⟲ Mutants "the Continue names it", "a note goes alone" (Chase, 2026-11-05: no typed line for this). A process only the last looks find is waited for on a mark run, and nothing names it
  /// (headed-89 U6). On every STATUS, what goes into the pane is what would go with no process at all, the kickoff too, and nothing follows at the next prompt.
  func testALateProcessTypesNothingNewInThePane() async throws {
    for status in ["working", "waiting", "blocked", "done", "something else"] {
      let calm = try await RotationFixture.make()
      calm.turnEnds.setHandoff(.handoff(status: status))
      let calmEnd = await runAtTheMark(calm, protected: [], scans: [])
      XCTAssertEqual(calmEnd?.phase, .rotated, status)
      XCTAssertNil(calmEnd?.stoppedNote, status)

      let late = try await RotationFixture.make()
      late.turnEnds.setHandoff(.handoff(status: status))
      let lateEnd = await runAtTheMark(late, protected: [], scans: [[], [worker], [worker], []], waits: 2)
      XCTAssertEqual(lateEnd?.phase, .rotated, status)
      XCTAssertNil(lateEnd?.stoppedNote, status)
      await expectTrue(await late.log.contains("end#1"), status)

      let calmKickoff = await calm.launcher.lastKickoff
      let lateKickoff = await late.launcher.lastKickoff
      XCTAssertEqual(lateKickoff, calmKickoff, status)
      await calm.coordinator.observe(calm.observation(calm.second.generation, fraction: 0.05))
      await late.coordinator.observe(late.observation(late.second.generation, fraction: 0.05))
      let calmWrites = await calm.control.writes.map { "\($0.1.generation): \($0.0)" }
      let lateWrites = await late.control.writes.map { "\($0.1.generation): \($0.0)" }
      XCTAssertEqual(lateWrites, calmWrites, status)
      XCTAssertEqual(calmWrites.count, status == "working" ? 2 : 1, "\(status): the request, then one plain Continue on working: \(calmWrites)")
    }
  }

  /// ⟲ Mutants "a key keeps the Continue", "Cancel keeps it", "a new turn keeps it" (review-holds finding 1: a held line outlived a key and a Cancel, and landed after /new). A mark run stopped a
  /// process, and its Continue was held at its write. After a key, a Cancel, or a turn the owner started there (/new), nothing more goes into that pane, at any later prompt.
  func testNothingIsTypedAfterAKeyACancelOrANewTurn() async throws {
    let events: [(String, @Sendable (RotationFixture) async -> Void)] = [
      ("a key", { await $0.coordinator.activity(.userInput, of: $0.second) }),
      ("Cancel", { _ = await $0.coordinator.command(.cancel) }),
      ("/new", { await $0.coordinator.activity(.turnStarted(prompt: "/new"), of: $0.second) }),
    ]
    for (name, event) in events {
      let fixture = try await RotationFixture.make()
      await fixture.control.queueWriteOutcomes([.recorded, .held("agent is working")])
      let ended = await runAtTheMark(fixture, protected: [worker], scans: [[worker], [worker], [worker], [worker]])
      XCTAssertEqual(ended?.phase, .rotated, name)
      XCTAssertEqual(ended?.stoppedNote, "Rotated at 95%. Corc stopped worker.", name)
      let before = await fixture.control.writes.count
      XCTAssertEqual(before, 2, "\(name): the request, then the held Continue")
      await event(fixture)
      for _ in 0..<2 { await fixture.coordinator.observe(fixture.observation(fixture.second.generation, fraction: 0.05)) }
      let after = await fixture.control.writes.count
      XCTAssertEqual(after, before, "\(name): typed after it")
    }
  }

  // MARK: The owner is told

  /// ⟲ Mutant "says stopped of what ended by itself": a process gone by the last look ended on its own, and Corc doesn't claim it.
  func testAProcessThatEndedByItselfIsNotClaimed() async throws {
    let fixture = try await RotationFixture.make()
    let ended = await runAtTheMark(fixture, protected: [build], scans: [[build], [], []])
    XCTAssertEqual(ended?.phase, .rotated)
    XCTAssertNil(ended?.stoppedNote)
  }

  /// ⟲ Mutant "the pass stays in the episode": a run at the mark that rolls back leaves no pass. If the reading then falls below the mark, a process holds and asks, as it should.
  func testAPassAtTheMarkEndsWithItsRun() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.launcher.setFailure("no launch")
    let rolled = await runAtTheMark(fixture, protected: [build], scans: [[build]])
    XCTAssertEqual(rolled?.phase, .rolledBack)
    await expectEqual(await fixture.coordinator.episode.overriddenProcesses, [])
    await fixture.launcher.setFailure(nil)
    let below = await fixture.coordinator.observe(fixture.observation(fraction: 0.85, protected: [build]))
    XCTAssertEqual(below.wait, .backgroundProcesses([build]))
  }

  /// A rotation at the mark with nothing to stop says what it always said.
  func testNothingStoppedSaysNothing() async throws {
    let fixture = try await RotationFixture.make()
    let status = await fixture.rotateFully()
    XCTAssertEqual(status.phase, .rotated)
    XCTAssertNil(status.stoppedNote)
  }

  /// ⟲ Mutant "the line outlives its run": the next run takes it away.
  func testTheNextRunTakesTheLineAway() async throws {
    let fixture = try await RotationFixture.make()
    let ended = await runAtTheMark(fixture, protected: [build], scans: [[build], [build], [build], [build]])
    XCTAssertNotNil(ended?.stoppedNote)
    await fixture.coordinator.observe(fixture.observation(fixture.second.generation, fraction: 0.10, owner: .rotateNow))
    let next = await fixture.runEnd()
    XCTAssertEqual(next?.phase, .rotated)
    XCTAssertNil(next?.stoppedNote)
  }

  /// ⟲ Mutant "the notification forgets it": the Done notification says it too, for an owner who can't see the pane, and what else the fresh session didn't keep follows.
  func testTheNotificationNoteSaysItToo() {
    let line = "Rotated at 90%. Corc stopped npm."
    XCTAssertEqual(RotationStatus(phase: .rotated, stoppedNote: line).doneNote, line)
    XCTAssertEqual(RotationStatus(phase: .rotated, launchNote: "Kept nothing.", stoppedNote: line).doneNote, "\(line) Kept nothing.")
    XCTAssertEqual(RotationStatus(phase: .rotated, launchNote: "Kept nothing.").doneNote, "Kept nothing.")
    XCTAssertNil(RotationStatus(phase: .rotated).doneNote)
  }

  /// ⟲ lane-mark10 item 8 (headed-mark2: "Rotated at 15%." at an 18 % reading), mutant "the line says the mark": the line says the reading as the run began, 82 %, not the
  /// owner's mark, 80 %.
  func testTheLineSaysTheReading() async throws {
    let fixture = try await RotationFixture.make()
    let settings = RotationTrigger(softThreshold: 0.5, hardCeiling: 0.8, minimumNotice: 0)
    await fixture.control.queueBackgroundScans([[build], [build], [build], [build]])
    await fixture.coordinator.observe(fixture.observation(fraction: 0.82, protected: [build], settings: settings))
    let ended = await fixture.runEnd()
    XCTAssertEqual(ended?.stoppedNote, "Rotated at 82%. Corc stopped npm.")
  }

  /// A predecessor that didn't end stays for launch recovery: nothing says it stopped.
  func testAPredecessorThatDidNotEndClaimsNothing() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.control.setEndsSucceed(false)
    let ended = await runAtTheMark(fixture, protected: [build], scans: [[build], [build], [build], [build]])
    XCTAssertEqual(ended?.phase, .rotated)
    XCTAssertNil(ended?.stoppedNote)
  }
}
