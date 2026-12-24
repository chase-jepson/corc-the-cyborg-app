import AgentStateCore
import Foundation
import SessionAllocation
import XCTest
@testable import SessionRotation

/// Clicking Rotate Now mustn't be worse than not clicking (Chase, 2026-11-05). Rotate Now clicked at 85 % with a background process stays a request, and it waited for Rotate Anyway past 90 %: a click made a
/// pane stall where no click wouldn't. Once a reading reaches the mark on the automatic path, a request that waits only on a banner-named process stops it as the mark does, with the same owner's line.
/// Everything else about a request stays, and a move to another account or vendor waits as it did.
final class RotateNowAtTheMarkTests: XCTestCase {
  private let build = ProtectedOperation(kind: .process, name: "npm", pid: 4242)
  private let git = ProtectedOperation(kind: .process, name: "git", pid: 7171)
  private let rotateNow = RotationPlan(reason: .owner, origin: .agentWritten, target: nil, initiator: .owner)

  private func decide(
    _ fixture: RotationFixture, fraction: Double = 0.95, input: RotationInputState = .atPrompt, protected: [ProtectedOperation], request: RotationPlan,
    settings: RotationTrigger = RotationFixture.immediate, isOptedOut: Bool = false, isGoalDriven: Bool = false, episode: RotationEpisode = .none,
    guards: RotationGuards = .none, activeAccount: Subscription? = RotationFixture.account
  ) -> PolicyDecision {
    let observation = fixture.observation(
      fraction: fraction, input: input, protected: protected, settings: settings, isGoalDriven: isGoalDriven, isOptedOut: isOptedOut)
    return RotationTriggerPolicy().decide(
      PolicyInput(observation: observation, episode: episode, guards: guards, request: request, now: fixture.clock.now(), activeAccount: activeAccount))
  }

  private func waits(_ plan: RotationPlan, on processes: [ProtectedOperation]) -> PolicyDecision {
    .waiting(phase: .awaitingSafePoint, plan: plan, wait: .backgroundProcesses(processes), isForced: false)
  }

  /// ⟲ Mutants "a click stays a wait" (the policy) and "the run doesn't stop it" (the run): Rotate Now at 85 % waits for npm, with Rotate Anyway. A reading at 90 % on Automatic stops npm and rotates,
  /// on Claude and Codex, and says so as the mark does: the kickoff names npm, and so does the owner's line. It is still the owner's run: no automatic start counts against the hourly cap.
  func testRotateNowWaitingAt85ActsWhenAReadingCrossesTheMark() async throws {
    for account in [Subscription.claudePersonal, .codexPersonal] {
      let fixture = try await RotationFixture.make(account: account)
      let waiting = await fixture.coordinator.observe(fixture.observation(fraction: 0.85, owner: .rotateNow, protected: [build]))
      XCTAssertEqual(waiting.wait, .backgroundProcesses([build]), "\(account): it waits below the mark")
      await expectEqual(await fixture.control.writtenLines, [])

      await fixture.control.queueBackgroundScans([[build], [build], [build], [build]])
      await fixture.coordinator.observe(fixture.observation(fraction: 0.90, protected: [build]))
      let ended = await fixture.runEnd()

      XCTAssertEqual(ended?.phase, .rotated, "\(account)")
      await expectTrue(await fixture.log.contains("end#1"), "\(account): retire is what stops it")
      XCTAssertEqual(ended?.stoppedNote, "Rotated at 90%. Corc stopped npm.", "\(account)")
      let kickoff = try await unwrap(await fixture.launcher.lastKickoff)
      XCTAssertTrue(kickoff.contains("background process was still running: npm."), "\(account): \(kickoff)")
      await expectEqual(await fixture.coordinator.guards.automaticStarts, [], "\(account): the owner's run")
    }
  }

  /// At the mark, each request of the owner's on the session's own account goes as the mark would: Rotate Now, Rotate To another model, Start Fresh Session, and Try Again's own request.
  func testEveryRequestOnTheOwnAccountGoesAtTheMark() async throws {
    let fixture = try await RotationFixture.make()
    let model = RotationPlan(reason: .owner, origin: .agentWritten, target: RotationTarget(account: RotationFixture.account, model: "sonnet"), initiator: .owner)
    let fresh = RotationPlan(reason: .contextFull, origin: .commandOSBuilt, target: nil, initiator: .owner)
    let tryAgain = RotationPlan(reason: .context, origin: .agentWritten, target: nil, initiator: .owner)
    for plan in [rotateNow, model, fresh, tryAgain] {
      XCTAssertEqual(decide(fixture, protected: [build], request: plan), .start(plan, isForced: false), "\(plan)")
    }
  }

  /// ⟲ Mutant "any move goes": a move to another account or vendor isn't the mark's run, so it waits at the banner, as it did. So does one whose own account Corc doesn't know.
  func testAMoveToAnotherAccountStillWaits() async throws {
    let fixture = try await RotationFixture.make()
    let work = RotationPlan(
      reason: .owner, origin: .agentWritten, target: RotationTarget(account: .claudeWork, model: RotationFixture.model), initiator: .owner)
    let codex = RotationPlan(reason: .usageNear, origin: .agentWritten, target: RotationTarget(account: .codexPersonal, model: "gpt-6-sol"), initiator: .owner)
    let own = RotationPlan(reason: .owner, origin: .agentWritten, target: RotationTarget(account: RotationFixture.account, model: "sonnet"), initiator: .owner)
    XCTAssertEqual(decide(fixture, protected: [build], request: work), waits(work, on: [build]))
    XCTAssertEqual(decide(fixture, protected: [build], request: codex), waits(codex, on: [build]))
    XCTAssertEqual(decide(fixture, protected: [build], request: own, activeAccount: nil), waits(own, on: [build]))
  }

  /// ⟲ Mutant "the click alone decides": where the mark wouldn't run on its own, a request waits as it did. Below the mark, on Ask first, on Off, on Don't Rotate This Session, in a goal's session
  /// that compacts by itself, at a full context, and under a hold of the automatic path.
  func testWhereTheMarkWouldNotRunARequestStillWaits() async throws {
    let fixture = try await RotationFixture.make()
    XCTAssertEqual(decide(fixture, fraction: 0.89, protected: [build], request: rotateNow), waits(rotateNow, on: [build]), "below the mark")
    XCTAssertEqual(
      decide(fixture, protected: [build], request: rotateNow, settings: RotationTrigger(minimumNotice: 0, mode: .askFirst)), waits(rotateNow, on: [build]), "Ask first")
    XCTAssertEqual(
      decide(fixture, protected: [build], request: rotateNow, settings: RotationTrigger(minimumNotice: 0, mode: .off)), waits(rotateNow, on: [build]), "Off")
    XCTAssertEqual(decide(fixture, protected: [build], request: rotateNow, isOptedOut: true), waits(rotateNow, on: [build]), "Don't Rotate This Session")
    XCTAssertEqual(decide(fixture, protected: [build], request: rotateNow, isGoalDriven: true), waits(rotateNow, on: [build]), "a goal compacts by itself")
    let fresh = RotationPlan(reason: .contextFull, origin: .commandOSBuilt, target: nil, initiator: .owner)
    XCTAssertEqual(decide(fixture, input: .contextExhausted, protected: [build], request: fresh), waits(fresh, on: [build]), "a full context")
    XCTAssertEqual(
      decide(fixture, protected: [build], request: rotateNow, guards: RotationGuards(consecutiveFailures: 99)), waits(rotateNow, on: [build]), "paused after failures")
  }

  /// ⟲ The mark gives its notice first, and so does a request that stands in for it: a click at 95 % waits out the notice, then goes.
  func testTheMarksNoticeComesFirst() async throws {
    let fixture = try await RotationFixture.make()
    let notice = RotationTrigger(minimumNotice: 120)
    XCTAssertEqual(decide(fixture, protected: [build], request: rotateNow, settings: notice), waits(rotateNow, on: [build]))
    let since = RotationEpisode.none.starting(at: fixture.clock.now().addingTimeInterval(-120))
    XCTAssertEqual(decide(fixture, protected: [build], request: rotateNow, settings: notice, episode: since), .start(rotateNow, isForced: false))
  }

  /// ⟲ Corc never stops git: what else the request waits on goes, and git still holds.
  func testGitStillHoldsARequestAtTheMark() async throws {
    let fixture = try await RotationFixture.make()
    XCTAssertEqual(decide(fixture, protected: [build, git], request: rotateNow), waits(rotateNow, on: [git]))
  }

  // MARK: The pause for processes that keep starting (review-holds round 2, probe P11)

  /// ⟲ Mutant "a click keeps the pause": two rollbacks for a process born in the handoff turn paused the run for Try Again. Past the mark, with no click, the mark goes on and stops it. A pending
  /// Rotate Now goes on the same way: a click never leaves a rotation waiting that would go without it.
  func testThePauseForProcessesThatKeepStartingEndsAtTheMarkForAClickToo() async throws {
    let fixture = try await RotationFixture.make()
    let worker = ProtectedOperation(kind: .process, name: "worker", pid: 6161)
    let keeps = RotationGuards(goalRollbacks: 2, ownHoldWords: .processesKeepStarting([worker]))
    let observation = fixture.observation(fraction: 0.95, protected: [worker])
    let automatic = RotationPlan(reason: .context, origin: .agentWritten, target: nil, initiator: .automatic)
    let policy = RotationTriggerPolicy()
    XCTAssertEqual(policy.decide(PolicyInput(observation: observation, guards: keeps, now: fixture.clock.now())), .start(automatic, isForced: true), "no click")
    XCTAssertEqual(
      policy.decide(PolicyInput(observation: observation, guards: keeps, request: rotateNow, now: fixture.clock.now(), activeAccount: RotationFixture.account)),
      .start(rotateNow, isForced: false), "a pending Rotate Now")
  }

  /// ⟲ Mutant "one stoppable process passes a click's pause" (`allSatisfy` → `contains(where:)`): only a pause the mark itself passes, on the same terms. Git's pause holds, alone or beside a worker,
  /// and so do the pause for a session's own turns, Q124 below the mark, a move to another account, and every place the mark wouldn't run on its own.
  func testAClicksPauseHoldsWhereTheMarksWould() async throws {
    let fixture = try await RotationFixture.make()
    let worker = ProtectedOperation(kind: .process, name: "worker", pid: 6161)
    func pause(_ wait: RotationWait) -> RotationGuards { RotationGuards(goalRollbacks: 2, ownHoldWords: wait) }
    func held(_ plan: RotationPlan, _ wait: RotationWait) -> PolicyDecision { .waiting(phase: .pending, plan: plan, wait: wait, isForced: false) }
    let keeps = RotationWait.processesKeepStarting([worker])
    for wait in [RotationWait.processesKeepStarting([git]), .processesKeepStarting([worker, git])] {
      XCTAssertEqual(decide(fixture, protected: [worker, git], request: rotateNow, guards: pause(wait)), held(rotateNow, wait), "\(wait)")
    }
    let turns = RotationGuards(goalRollbacks: 2, isLastOwnTurnABackgroundTask: true)
    XCTAssertEqual(decide(fixture, protected: [], request: rotateNow, guards: turns), held(rotateNow, .backgroundTasksKeepWorking), "own turns")
    XCTAssertEqual(decide(fixture, fraction: 0.89, protected: [worker], request: rotateNow, guards: pause(keeps)), held(rotateNow, keeps), "Q124 below the mark")
    let work = RotationPlan(
      reason: .owner, origin: .agentWritten, target: RotationTarget(account: .claudeWork, model: RotationFixture.model), initiator: .owner)
    XCTAssertEqual(decide(fixture, protected: [worker], request: work, guards: pause(keeps)), held(work, keeps), "another account")
    XCTAssertEqual(
      decide(fixture, protected: [worker], request: rotateNow, settings: RotationTrigger(minimumNotice: 0, mode: .askFirst), guards: pause(keeps)), held(rotateNow, keeps), "Ask first")
    XCTAssertEqual(
      decide(fixture, protected: [worker], request: rotateNow, settings: RotationTrigger(minimumNotice: 0, mode: .off), guards: pause(keeps)), held(rotateNow, keeps), "Off")
    XCTAssertEqual(decide(fixture, protected: [worker], request: rotateNow, isOptedOut: true, guards: pause(keeps)), held(rotateNow, keeps), "Don't Rotate This Session")
  }

  /// ⟲ The night the review saw (probe P11): Rotate Now at 80 %, then two handoff turns that each start a process, pause the run for Try Again. A reading past 90 % goes on with no Try Again: it
  /// stops the process and rotates, and says so as the mark does.
  func testRotateNowPausedBelowTheMarkGoesWhenAReadingCrossesIt() async throws {
    let fixture = try await RotationFixture.make()
    func born(_ round: Int) -> ProtectedOperation { ProtectedOperation(kind: .process, name: "worker", pid: Int32(7_000 + round)) }
    for round in 1...2 {
      await fixture.control.queueBackgroundScans([[born(round)], [born(round)]])
      let seen = await fixture.coordinator.observe(fixture.observation(fraction: 0.80, owner: round == 1 ? .rotateNow : nil))
      XCTAssertNil(seen.wait, "try \(round) never started")
      let didWait = await fixture.clock.advanceWhenSleeping(by: ProtectedOperation.heldAfter)
      XCTAssertTrue(didWait, "try \(round)")
      _ = await fixture.runEnd()
    }
    let paused = await fixture.coordinator.observe(fixture.observation(fraction: 0.80, protected: [born(2)]))
    XCTAssertEqual(paused.wait, .processesKeepStarting([born(2)]), "paused below the mark, as Q124 says")

    await fixture.control.queueBackgroundScans([[born(2)], [born(2)], [born(2)], [born(2)]])
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95, protected: [born(2)]))
    let ended = await fixture.runEnd()

    XCTAssertEqual(ended?.phase, .rotated, "\(String(describing: ended?.wait))")
    await expectTrue(await fixture.log.contains("end#1"))
    XCTAssertEqual(ended?.stoppedNote, "Rotated at 95%. Corc stopped worker.")
    await expectEqual(await fixture.launcher.requests.count, 3)
    await expectEqual(await fixture.coordinator.guards.automaticStarts, [], "the owner's run")
  }
}
