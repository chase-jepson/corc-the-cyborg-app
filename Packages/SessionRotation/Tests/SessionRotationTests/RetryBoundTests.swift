import struct AgentSignalsCore.SessionDependents
import enum AgentSignalsCore.TurnSettle
import AgentStateCore
import Foundation
import SessionAllocation
import XCTest
@testable import SessionRotation

/// lane-proc R1 (headed QA 2026-10-11): no rollback the run follows with a try of its own may repeat without
/// bound. A real Claude started a process in every handoff turn, and it ended again 30 s later: the rotation
/// rolled back for it ("background processes started during the handoff"), went back to the safe point, and
/// typed a new handoff request by itself as soon as the process was gone — four requests in 102 s, a fresh
/// session started and retired each time, until Cancel. Such a rollback now counts with the own-turn ones
/// toward the one bound per episode: the second in a row holds until Try Again.
final class RetryBoundTests: XCTestCase {
  /// More tries than the bound allows: a run without the bound makes all of them.
  private static let tries = 5

  private func born(_ round: Int) -> ProtectedOperation {
    ProtectedOperation(kind: .process, name: "worker", pid: Int32(7_000 + round))
  }

  /// One try: a process that no banner named is in both of the cutover's looks, and gone again at the next
  /// observation. nil when the observation started no run (a hold).
  private func tryWithAProcessBornInTheHandoff(
    _ fixture: RotationFixture, round: Int, _ observation: RotationObservation
  ) async -> RotationStatus? {
    await fixture.control.queueBackgroundScans([[born(round)], [born(round)]])
    let seen = await fixture.coordinator.observe(observation)
    guard seen.wait == nil, seen.phase != .nominal else { return nil }
    let didWait = await fixture.clock.advanceWhenSleeping(by: ProtectedOperation.heldAfter)
    XCTAssertTrue(didWait, "try \(round) never waited between its two looks")
    return await fixture.runEnd()
  }

  /// The handoff requests typed so far (a won rotation also types "Continue" into the fresh session).
  private func handoffRequests(_ fixture: RotationFixture) async -> Int {
    await fixture.control.writtenLines.filter { $0.contains("CORC-HANDOFF-BEGIN") }.count
  }

  // MARK: Background processes

  /// ⟲ Chase's Rotate Now, and a process born in every handoff turn that ends by itself: two handoff requests,
  /// then the hold with Try Again. Counted, not timed: a run with no bound types `tries` requests.
  func testAProcessBornInEveryHandoffHoldsAfterTwoRollbacks() async throws {
    let fixture = try await RotationFixture.make()
    var runs = 0
    for round in 1...Self.tries {
      let observation = fixture.observation(fraction: 0.10, owner: round == 1 ? .rotateNow : nil)
      guard await tryWithAProcessBornInTheHandoff(fixture, round: round, observation) != nil else { break }
      runs += 1
    }

    XCTAssertEqual(runs, 2, "the run tried again by itself after the second rollback")
    await expectEqual(await handoffRequests(fixture), 2, "a third handoff request with no Try Again")
    await expectEqual(await fixture.launcher.requests.count, 2, "a third fresh session with no Try Again")
    let held = await fixture.coordinator.observe(fixture.observation(fraction: 0.10))
    XCTAssertEqual(held.phase, .pending)
    XCTAssertEqual(held.wait, .processesKeepStarting([born(2)]), "the hold names the latest rollback's processes")
    XCTAssertNil(held.lastRollback, "a hold, not a failure banner")
    await expectEqual(await fixture.coordinator.guards.goalRollbacks, 2)
    await expectEqual(await fixture.coordinator.guards.consecutiveFailures, 0)
    try await expectEqual(try await fixture.lineage().activeGeneration, .first)
  }

  /// ⟲ The rollback itself shows the hold, not the banner that offers Rotate Anyway: no observation in between
  /// shows a button that would start a third try.
  func testTheSecondRollbackItselfShowsTheHold() async throws {
    let fixture = try await RotationFixture.make()
    let first = await tryWithAProcessBornInTheHandoff(
      fixture, round: 1, fixture.observation(fraction: 0.10, owner: .rotateNow))
    XCTAssertEqual(first?.phase, .awaitingSafePoint)
    XCTAssertEqual(first?.wait, .backgroundProcesses([born(1)]), "the first rollback names it, as before")

    let second = await tryWithAProcessBornInTheHandoff(fixture, round: 2, fixture.observation(fraction: 0.10))

    XCTAssertEqual(second?.phase, .pending)
    XCTAssertEqual(second?.wait, .processesKeepStarting([born(2)]))
  }

  /// ⟲ Try Again starts the count over: one more handoff request, and with no process this time the rotation
  /// finishes.
  func testTryAgainTypesOneMoreRequest() async throws {
    let fixture = try await RotationFixture.make()
    _ = await tryWithAProcessBornInTheHandoff(fixture, round: 1, fixture.observation(fraction: 0.10, owner: .rotateNow))
    _ = await tryWithAProcessBornInTheHandoff(fixture, round: 2, fixture.observation(fraction: 0.10))
    let held = await fixture.coordinator.observe(fixture.observation(fraction: 0.10))
    XCTAssertEqual(held.wait, .processesKeepStarting([born(2)]))

    await fixture.coordinator.command(.tryAgain)
    await expectEqual(await fixture.coordinator.guards.goalRollbacks, 0)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.10))
    let ended = await fixture.runEnd()

    XCTAssertEqual(ended?.phase, .rotated)
    await expectEqual(await handoffRequests(fixture), 3, "Try Again types exactly one more request")
  }

  /// ⟲ Not Now on the hold drops Chase's own request, as on the own-turn hold: nothing is due any more, and no
  /// request is typed.
  func testNotNowOnTheHoldDropsTheRequest() async throws {
    let fixture = try await RotationFixture.make()
    _ = await tryWithAProcessBornInTheHandoff(fixture, round: 1, fixture.observation(fraction: 0.10, owner: .rotateNow))
    _ = await tryWithAProcessBornInTheHandoff(fixture, round: 2, fixture.observation(fraction: 0.10))

    await fixture.coordinator.command(.notNow)
    let after = await fixture.coordinator.observe(fixture.observation(fraction: 0.10))
    _ = await fixture.runEnd(within: 1)

    XCTAssertNil(after.wait, "\(after)")
    await expectEqual(await handoffRequests(fixture), 2)
  }

  /// ⟲ An automatic rotation holds the same way: the due trigger starts no third run.
  func testAnAutomaticRotationHoldsTheSameWay() async throws {
    let fixture = try await RotationFixture.make()
    var runs = 0
    for round in 1...Self.tries {
      guard await tryWithAProcessBornInTheHandoff(fixture, round: round, fixture.observation(fraction: 0.80)) != nil
      else { break }
      runs += 1
    }

    XCTAssertEqual(runs, 2)
    let held = await fixture.coordinator.observe(fixture.observation(fraction: 0.80))
    XCTAssertEqual(held.phase, .pending)
    XCTAssertEqual(held.wait, .processesKeepStarting([born(2)]))
    await expectEqual(await handoffRequests(fixture), 2)
  }

  // MARK: One bound for every kind

  /// ⟲ The count is one: a turn Claude started on its own, then a process born in the handoff — or the other
  /// way round — is two rollbacks the run retried, and the hold speaks the latest one's words.
  func testAnOwnTurnAndAProcessCountTogether() async throws {
    let processLast = try await RotationFixture.make()
    await processLast.control.queueTurnLooks([.backgroundTaskTurnRunning])
    let first = await processLast.rotateFullyWithin(fraction: 0.80)
    XCTAssertEqual(first?.wait, .notAtPrompt(RotationRollback.backgroundTaskTurn.description))
    let second = await tryWithAProcessBornInTheHandoff(processLast, round: 2, processLast.observation(fraction: 0.80))
    XCTAssertEqual(second?.phase, .pending)
    XCTAssertEqual(second?.wait, .processesKeepStarting([born(2)]))

    let turnLast = try await RotationFixture.make()
    _ = await tryWithAProcessBornInTheHandoff(turnLast, round: 1, turnLast.observation(fraction: 0.80))
    await turnLast.control.queueTurnLooks([.backgroundTaskTurnRunning])
    let held = await turnLast.rotateFullyWithin(fraction: 0.80)
    XCTAssertEqual(held?.phase, .pending)
    XCTAssertEqual(held?.wait, .backgroundTasksKeepWorking, "the latest rollback was Claude's own turn")
    await expectEqual(await handoffRequests(turnLast), 2)
  }

  // MARK: Teammates, sub-agents, scheduled tasks

  /// ⟲ A sub-agent that starts in every handoff turn and ends by itself: the same loop, the same bound. The
  /// first rollback asks on the banner that names it; once it is gone the run tries again; the second holds.
  func testDependentsStartedInEveryHandoffHoldAfterTwoRollbacks() async throws {
    let fixture = try await RotationFixture.make()
    let started = SessionDependents(subAgents: 1)
    var runs = 0
    for round in 1...Self.tries {
      await fixture.control.queueDependents([started])
      let seen = await fixture.coordinator.observe(fixture.observation(fraction: 0.10, owner: round == 1 ? .rotateNow : nil))
      guard seen.wait == nil, seen.phase != .nominal else { break }
      let ended = await fixture.runEnd()
      XCTAssertEqual(ended?.wait, .subAgentsRunning(started), "try \(round)")
      runs += 1
    }

    XCTAssertEqual(runs, 2, "the run tried again by itself after the second rollback")
    await expectEqual(await handoffRequests(fixture), 2, "a third handoff request with no Try Again")
    let held = await fixture.coordinator.observe(fixture.observation(fraction: 0.10))
    XCTAssertEqual(held.phase, .pending)
    XCTAssertEqual(held.wait, .dependentsKeepStarting(started))
  }

  // MARK: A session that can't run a turn (review-proc MUST-1)

  private static let modes: [RotationMode] = [.automatic, .askFirst]

  /// How many runs start when a process is born in every try: `first`, then `later` again and again. After a
  /// round that starts none the clock moves on past the hourly cap's hour, so that cap is never what stops a run.
  private func runsWithAProcessBornInEveryTry(
    _ fixture: RotationFixture, first: RotationObservation, then later: RotationObservation
  ) async -> Int {
    var runs = 0
    for round in 1...Self.tries + 3 {
      if await tryWithAProcessBornInTheHandoff(fixture, round: round, round == 1 ? first : later) != nil {
        runs += 1
      } else {
        fixture.clock.advance(by: RotationGuards.hour + 1)
      }
    }
    return runs
  }

  private func expectTheHold(
    _ fixture: RotationFixture, at observation: RotationObservation, launches: Int, _ note: String,
    file: StaticString = #filePath, line: UInt = #line
  ) async {
    let held = await fixture.coordinator.observe(observation)
    XCTAssertEqual(held.phase, .pending, note, file: file, line: line)
    XCTAssertEqual(held.wait, .processesKeepStarting([born(2)]), note, file: file, line: line)
    await expectEqual(await fixture.launcher.requests.count, launches, "fresh sessions: \(note)", file: file, line: line)
    await expectEqual(await handoffRequests(fixture), 0, "a blocked session is never typed into (I30): \(note)", file: file, line: line)
  }

  /// ⟲ review-proc P1: a full session, the owner's Start Fresh Session, a process in both looks of every try.
  /// Exactly two fresh sessions, then the hold — with Rotation Automatic, where the full context is a trigger of
  /// its own, and with Ask first. Before, the hold was gated on "the agent can run a turn": three an hour, for good.
  func testAFullSessionsOwnRequestHoldsAfterTwoRollbacks() async throws {
    for mode in Self.modes {
      let fixture = try await RotationFixture.make()
      let settings = RotationTrigger(minimumNotice: 0, mode: mode)
      func full(_ owner: OwnerCommand? = nil) -> RotationObservation {
        fixture.observation(input: .contextExhausted, owner: owner, settings: settings)
      }

      let runs = await runsWithAProcessBornInEveryTry(fixture, first: full(.startFreshSession), then: full())

      XCTAssertEqual(runs, 2, "a third fresh session started by itself (\(mode))")
      await expectTheHold(fixture, at: full(), launches: 2, "\(mode)")
      await expectEqual(await fixture.coordinator.request != nil, true, "the owner's request is kept, and held (\(mode))")
    }
  }

  /// ⟲ The second rollback in a full session shows the hold itself: no observation in between shows the
  /// banner that offers Rotate Anyway.
  func testTheSecondRollbackInAFullSessionItselfShowsTheHold() async throws {
    let fixture = try await RotationFixture.make()
    let first = await tryWithAProcessBornInTheHandoff(
      fixture, round: 1, fixture.observation(input: .contextExhausted, owner: .startFreshSession))
    XCTAssertEqual(first?.wait, .backgroundProcesses([born(1)]), "the first rollback names it, as before")

    let second = await tryWithAProcessBornInTheHandoff(fixture, round: 2, fixture.observation(input: .contextExhausted))

    XCTAssertEqual(second?.phase, .pending)
    XCTAssertEqual(second?.wait, .processesKeepStarting([born(2)]))
    XCTAssertEqual(second?.isContextFull, true)
  }

  /// ⟲ The full context's own trigger, with no click, starts nothing on any setting: a full context always asks
  /// (Chase's Q115, 2026-10-12), so there is no try to bound.
  func testAFullSessionsAutomaticTriggerStartsNothing() async throws {
    let automatic = try await RotationFixture.make()
    let full = automatic.observation(input: .contextExhausted)
    let runs = await runsWithAProcessBornInEveryTry(automatic, first: full, then: full)
    XCTAssertEqual(runs, 0, "Automatic started a fresh session for a full context with no click")
    await expectEqual(await automatic.coordinator.observe(full).wait, .askFirst)

    let askFirst = try await RotationFixture.make()
    let asking = askFirst.observation(input: .contextExhausted, settings: RotationTrigger(minimumNotice: 0, mode: .askFirst))
    let asked = await runsWithAProcessBornInEveryTry(askFirst, first: asking, then: asking)
    XCTAssertEqual(asked, 0, "Ask first started a fresh session with no click")
  }

  /// ⟲ review-proc P2: a hard usage limit's automatic move (Keep working), a process in both looks of every try:
  /// two fresh sessions, then the hold. With Ask first nothing starts without the owner.
  func testALimitMoveHoldsAfterTwoRollbacks() async throws {
    let target = RotationTarget(account: RotationFixture.account, model: RotationFixture.model)
    let automatic = try await RotationFixture.make()
    let limited = automatic.observation(fraction: 0.10, input: .limitBlocked, usage: .limit(target))
    let runs = await runsWithAProcessBornInEveryTry(automatic, first: limited, then: limited)
    XCTAssertEqual(runs, 2, "a third fresh session started by itself")
    await expectTheHold(automatic, at: limited, launches: 2, "automatic")
    await expectEqual(await automatic.coordinator.status.isLimitBlocked, true)

    let askFirst = try await RotationFixture.make()
    let asking = askFirst.observation(
      fraction: 0.10, input: .limitBlocked, usage: .limit(target), settings: RotationTrigger(minimumNotice: 0, mode: .askFirst))
    let asked = await runsWithAProcessBornInEveryTry(askFirst, first: asking, then: asking)
    XCTAssertEqual(asked, 0, "Ask first started a fresh session with no click")
  }

  /// ⟲ The owner's own move out of a session at its limit (Hand Off: a built handoff) holds the same way, in
  /// both modes.
  func testAnOwnersMoveAtALimitHoldsAfterTwoRollbacks() async throws {
    for mode in Self.modes {
      let fixture = try await RotationFixture.make()
      let blocked = fixture.observation(
        fraction: 0.10, input: .limitBlocked, settings: RotationTrigger(minimumNotice: 0, mode: mode))
      await fixture.coordinator.observe(blocked)
      await fixture.control.queueBackgroundScans([[born(1)], [born(1)]])
      let started = await fixture.coordinator.rotate(
        to: RotationFixture.account, model: RotationFixture.model, reason: .usageLimit, handoff: .commandOSBuilt)
      XCTAssertNil(started.wait, "the move never started (\(mode))")
      let didWait = await fixture.clock.advanceWhenSleeping(by: ProtectedOperation.heldAfter)
      XCTAssertTrue(didWait, "\(mode)")
      _ = await fixture.runEnd()

      var runs = 1
      for round in 2...Self.tries + 3 {
        if await tryWithAProcessBornInTheHandoff(fixture, round: round, blocked) != nil { runs += 1 }
      }

      XCTAssertEqual(runs, 2, "a third fresh session started by itself (\(mode))")
      await expectTheHold(fixture, at: blocked, launches: 2, "\(mode)")
    }
  }

  /// ⟲ review-proc P4: the hold stands when the session turns full, or hits its limit, with no click. The kept
  /// request starts no third run, in either mode.
  func testTheHoldStandsWhenTheSessionTurnsBlocked() async throws {
    for mode in Self.modes {
      for input in [RotationInputState.contextExhausted, .limitBlocked] {
        let fixture = try await RotationFixture.make()
        let settings = RotationTrigger(minimumNotice: 0, mode: mode)
        _ = await tryWithAProcessBornInTheHandoff(
          fixture, round: 1, fixture.observation(fraction: 0.10, owner: .rotateNow, settings: settings))
        _ = await tryWithAProcessBornInTheHandoff(fixture, round: 2, fixture.observation(fraction: 0.10, settings: settings))
        let held = await fixture.coordinator.observe(fixture.observation(fraction: 0.10, settings: settings))
        XCTAssertEqual(held.wait, .processesKeepStarting([born(2)]))

        let blocked = fixture.observation(fraction: 0.10, input: input, settings: settings)
        let third = await tryWithAProcessBornInTheHandoff(fixture, round: 3, blocked)

        XCTAssertNil(third, "the kept request started run 3 by itself (\(mode), \(input))")
        let still = await fixture.coordinator.observe(blocked)
        XCTAssertEqual(still.phase, .pending, "\(mode), \(input)")
        XCTAssertEqual(still.wait, .processesKeepStarting([born(2)]), "\(mode), \(input)")
        await expectEqual(await fixture.launcher.requests.count, 2, "\(mode), \(input)")
      }
    }
  }

  // MARK: Every kind holds a blocked session (ruling change, b6 10-11; review-proc P3)

  /// What sends each try back: a process born in the run, a sub-agent that started in it, a turn Claude started
  /// after the handoff was taken (a teammate's idle notice, a finished background task), a Codex goal's turn.
  private enum Kind: CaseIterable {
    case process, dependents, claudeTurn, codexGoal
  }

  private static let started = SessionDependents(subAgents: 1)

  private func fixture(for kind: Kind) async throws -> RotationFixture {
    try await RotationFixture.make(account: kind == .codexGoal ? .codexPersonal : RotationFixture.account)
  }

  /// The hold after two rollbacks of `kind` (the process is the second try's).
  private func hold(of kind: Kind) -> RotationWait {
    switch kind {
    case .process: .processesKeepStarting([born(2)])
    case .dependents: .dependentsKeepStarting(Self.started)
    case .claudeTurn: .keptWorkingAfterHandoff
    case .codexGoal: .goalKeepsWorking
    }
  }

  /// One try that rolls back for `kind` after its fresh session started. nil when the observation started no run.
  private func tryThatRollsBack(
    _ fixture: RotationFixture, _ kind: Kind, round: Int, _ observation: RotationObservation
  ) async -> RotationStatus? {
    switch kind {
    case .process: return await tryWithAProcessBornInTheHandoff(fixture, round: round, observation)
    case .dependents: await fixture.control.queueDependents([Self.started])
    // The look before the save passes; the one before the cutover finds the turn.
    case .claudeTurn: await fixture.control.queueTurnLooks([.settled, .activitySinceHandoff])
    case .codexGoal: await fixture.control.queueTurnLooks([.settled, .turnRunning])
    }
    let seen = await fixture.coordinator.observe(observation)
    guard seen.wait == nil, seen.phase != .nominal else { return nil }
    return await fixture.runEnd()
  }

  /// Nothing queued sends the next run back.
  private func clearQueues(_ fixture: RotationFixture) async {
    await fixture.control.queueBackgroundScans([])
    await fixture.control.queueDependents([])
    await fixture.control.queueTurnLooks([])
  }

  /// How many runs start when every try rolls back for `kind`; the clock moves past the hourly cap's hour after
  /// each round that starts none.
  private func runs(
    _ fixture: RotationFixture, _ kind: Kind, first: RotationObservation, then later: RotationObservation
  ) async -> Int {
    var runs = 0
    for round in 1...Self.tries + 3 {
      if await tryThatRollsBack(fixture, kind, round: round, round == 1 ? first : later) != nil {
        runs += 1
      } else {
        fixture.clock.advance(by: RotationGuards.hour + 1)
      }
    }
    return runs
  }

  /// ⟲ review-proc P3, for every kind: a full session, a rollback at the cut-over of every try. The owner's
  /// Start Fresh Session gets exactly two fresh sessions, then the hold, in Automatic and in Ask first. Before,
  /// an own-turn rollback there put his request back each time: 8 fresh sessions in 8 rounds, no hold, and no
  /// hourly cap either, since the plan was his.
  func testEveryKindHoldsAFullSessionsOwnRequestAfterTwoRollbacks() async throws {
    for kind in Kind.allCases {
      for mode in Self.modes {
        let fixture = try await fixture(for: kind)
        let settings = RotationTrigger(minimumNotice: 0, mode: mode)
        let full = fixture.observation(input: .contextExhausted, settings: settings)
        let first = fixture.observation(input: .contextExhausted, owner: .startFreshSession, settings: settings)

        let started = await runs(fixture, kind, first: first, then: full)

        XCTAssertEqual(started, 2, "a third fresh session started by itself (\(kind), \(mode))")
        await expectEqual(await fixture.launcher.requests.count, 2, "\(kind), \(mode)")
        let held = await fixture.coordinator.observe(full)
        XCTAssertEqual(held.phase, .pending, "\(kind), \(mode)")
        XCTAssertEqual(held.wait, hold(of: kind), "\(kind), \(mode)")
        XCTAssertTrue(held.isContextFull, "\(kind), \(mode)")
      }
    }
  }

  /// ⟲ The full context's own trigger starts no fresh session for any kind, on any setting: a full context always
  /// asks (Q115). Only the owner's Start Fresh Session starts one, and the test above bounds that.
  func testNoKindStartsAFullSessionsAutomaticTrigger() async throws {
    for kind in Kind.allCases {
      let automatic = try await fixture(for: kind)
      let full = automatic.observation(input: .contextExhausted)
      let started = await runs(automatic, kind, first: full, then: full)
      XCTAssertEqual(started, 0, "Automatic started a fresh session for a full context with no click (\(kind))")
      let status = await automatic.coordinator.observe(full)
      XCTAssertEqual(status.wait, .askFirst, "\(kind)")
      await expectEqual(await automatic.launcher.requests.count, 0, "\(kind)")

      let askFirst = try await fixture(for: kind)
      let asking = askFirst.observation(input: .contextExhausted, settings: RotationTrigger(minimumNotice: 0, mode: .askFirst))
      let asked = await runs(askFirst, kind, first: asking, then: asking)
      XCTAssertEqual(asked, 0, "Ask first started a fresh session with no click (\(kind))")
    }
  }

  /// ⟲ Each of the owner's three ways out works from every kind of hold in a full session, in both modes: Start
  /// Fresh Session is his own try, as Try Again is, and no hold swallows it (what review-cx3 L1 wanted); Not Now
  /// drops his request and starts nothing.
  func testEveryWayOutWorksFromEveryHoldInAFullSession() async throws {
    for kind in Kind.allCases {
      for mode in Self.modes {
        let settings = RotationTrigger(minimumNotice: 0, mode: mode)
        let note = "\(kind), \(mode)"
        func held() async throws -> (RotationFixture, RotationObservation) {
          let fixture = try await fixture(for: kind)
          let full = fixture.observation(input: .contextExhausted, settings: settings)
          let first = fixture.observation(input: .contextExhausted, owner: .startFreshSession, settings: settings)
          _ = await tryThatRollsBack(fixture, kind, round: 1, first)
          _ = await tryThatRollsBack(fixture, kind, round: 2, full)
          let status = await fixture.coordinator.observe(full)
          XCTAssertEqual(status.wait, hold(of: kind), note)
          await expectEqual(await fixture.launcher.requests.count, 2, note)
          await clearQueues(fixture)
          return (fixture, full)
        }

        let (fresh, _) = try await held()
        await fresh.coordinator.observe(fresh.observation(input: .contextExhausted, owner: .startFreshSession, settings: settings))
        let afterFresh = await fresh.runEnd()
        XCTAssertEqual(afterFresh?.phase, .rotated, "the hold swallowed Start Fresh Session (\(note))")
        await expectEqual(await fresh.launcher.requests.count, 3, note)

        let (again, full) = try await held()
        await again.coordinator.command(.tryAgain)
        await again.coordinator.observe(full)
        let afterAgain = await again.runEnd()
        XCTAssertEqual(afterAgain?.phase, .rotated, "the hold swallowed Try Again (\(note))")
        await expectEqual(await again.launcher.requests.count, 3, note)

        let (later, stillFull) = try await held()
        await later.coordinator.command(.notNow)
        await expectNil(await later.coordinator.request, "Not Now kept the request (\(note))")
        let afterNotNow = await later.coordinator.observe(stillFull)
        _ = await later.runEnd(within: 1)
        await expectEqual(await later.launcher.requests.count, 2, "Not Now started a fresh session (\(note))")
        // The full context is still a trigger, and it asks on every setting (Q115): Start Fresh Session is his.
        XCTAssertEqual(afterNotNow.wait, .askFirst, note)
      }
    }
  }

  /// ⟲ At a hard usage limit a session has two ways out of every kind of hold: Try Again lets the limit's own
  /// move through, and Not Now starts nothing.
  func testTryAgainAndNotNowWorkFromEveryHoldAtAUsageLimit() async throws {
    for kind in Kind.allCases {
      func held() async throws -> (RotationFixture, RotationObservation) {
        let fixture = try await fixture(for: kind)
        let account = kind == .codexGoal ? Subscription.codexPersonal : RotationFixture.account
        let limited = fixture.observation(
          fraction: 0.10, input: .limitBlocked, usage: .limit(RotationTarget(account: account, model: RotationFixture.model)))
        let started = await runs(fixture, kind, first: limited, then: limited)
        XCTAssertEqual(started, 2, "a third fresh session started by itself (\(kind))")
        let status = await fixture.coordinator.observe(limited)
        XCTAssertEqual(status.phase, .pending, "\(kind)")
        XCTAssertEqual(status.wait, hold(of: kind), "\(kind)")
        XCTAssertTrue(status.isLimitBlocked, "\(kind)")
        await clearQueues(fixture)
        return (fixture, limited)
      }

      let (again, limited) = try await held()
      await again.coordinator.command(.tryAgain)
      await again.coordinator.observe(limited)
      let afterAgain = await again.runEnd()
      XCTAssertEqual(afterAgain?.phase, .rotated, "the hold swallowed Try Again (\(kind))")

      let (later, stillLimited) = try await held()
      await later.coordinator.command(.notNow)
      let afterNotNow = await later.coordinator.observe(stillLimited)
      _ = await later.runEnd(within: 1)
      XCTAssertEqual(afterNotNow.wait, hold(of: kind), "\(kind)")
      await expectEqual(await later.launcher.requests.count, 2, "Not Now started a fresh session (\(kind))")
    }
  }

  /// ⟲ The hold, pinned (ruling change, b6 10-11: review-cx3 L1's gate is gone): two counted rollbacks of ANY
  /// kind give the hold, in the latest one's words, whatever the plan; one gives none.
  func testTwoCountedRollbacksOfAnyKindGiveTheHold() {
    let dependents = SessionDependents(teammates: 1)
    let kinds: [(rollback: RotationRollback, hold: RotationWait)] = [
      (.turnStartedOnItsOwn, .goalKeepsWorking), (.backgroundTaskTurn, .backgroundTasksKeepWorking),
      (.turnStillRunning, .backgroundTasksKeepWorking), (.backgroundProcessesStarted([born(2)]), .processesKeepStarting([born(2)])),
      (.dependentsStarted(dependents), .dependentsKeepStarting(dependents)),
    ]
    for kind in kinds {
      XCTAssertNil(RotationGuards.none.recordingRollback(kind.rollback).retryHold, "\(kind.rollback)")
      for first in kinds {
        let guards = RotationGuards.none.recordingRollback(first.rollback).recordingRollback(kind.rollback)
        XCTAssertEqual(guards.retryHold, kind.hold, "\(first.rollback), then \(kind.rollback)")
      }
    }
  }

  // MARK: The words

  func testTheHoldsInWords() {
    let processes = [
      ProtectedOperation(kind: .process, name: "npm", pid: 1), ProtectedOperation(kind: .process, name: "node", pid: 2),
    ]
    XCTAssertEqual(
      RotationWait.processesKeepStarting(processes).description,
      "Background processes keep starting during the handoff (npm, node), so rotation is paused. Click Try Again when they are done.")
    XCTAssertEqual(
      RotationWait.dependentsKeepStarting(SessionDependents(subAgents: 1)).description,
      "New work keeps starting during the handoff (1 sub-agent), so rotation is paused. Click Try Again when it is done.")
  }

  /// The count's kinds, pinned: a held write keeps its own limit (nothing was typed), a failure counts as a
  /// failure, and Chase's own input is his.
  func testOnlyRollbacksTheRunRetriesCount() {
    let counted: [RotationRollback] = [
      .turnStartedOnItsOwn, .backgroundTaskTurn, .turnStillRunning, .backgroundProcessesStarted([born(1)]),
      .dependentsStarted(SessionDependents(teammates: 1)),
    ]
    let notCounted: [RotationRollback] = [
      .heldAtWrite("busy"), .youTyped, .unsentDraft, .cancelled, .noHandoff, .successorEnded, .processesUnreadable,
    ]
    for rollback in counted {
      XCTAssertEqual(RotationGuards.none.recordingRollback(rollback).goalRollbacks, 1, "\(rollback)")
      XCTAssertTrue(rollback.goesBackToTheSafePoint, "\(rollback)")
    }
    for rollback in notCounted {
      XCTAssertEqual(RotationGuards.none.recordingRollback(rollback).goalRollbacks, 0, "\(rollback)")
    }
  }
}
