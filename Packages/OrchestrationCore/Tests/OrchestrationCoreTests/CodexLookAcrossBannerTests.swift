@testable import AgentSignalsCore
import AgentStateCore
import Foundation
import SessionAllocation
import SessionRotation
import XCTest
@testable import OrchestrationCore

/// CX8d, finding 1 of the first real Codex rotation (docs/evidence/codex-live-cx8b-2026-11-04.md), through `CodexPlay`: a look reads `.notSeen` for a short window after a banner changes the
/// pane's height, as a real pane's does until its CLI redraws. A `/status`-style Enter with no record threw away a finished handoff there. These are the run's reproducers, and the case an
/// overnight run would meet: no click anywhere. And the worst outcome, pinned: a real draft stops the rotation at each look, in true words.
final class CodexLookAcrossBannerTests: CodexPlayTestCase {
  /// 40 %: under every mark.
  private let tokensUnderTheMarks = 103_360
  /// 90 %: past the forced mark.
  private let tokensPastTheMarks = 232_560

  /// The same with no tick, for a run that stops at its first look: a tick reads the owner's key as its own stop, "You typed", which is also true, and hides the look's words.
  private func stoppedWithNoTick(within seconds: TimeInterval = 5, file: StaticString = #filePath, line: UInt = #line) async -> RotationStatus {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
      let status = await coordinator.status
      if status.lastRollback != nil { return status }
      try? await Task.sleep(nanoseconds: 20_000_000)
    }
    let status = await coordinator.status
    XCTFail("no stop in \(seconds) s: \(status)", file: file, line: line)
    return status
  }

  private func activeGeneration() async -> Generation? { await store.load().lineage?.activeGeneration }

  /// A session some way along, whose owner ran `/status` `age` seconds ago and pressed nothing since.
  private func statusRan(secondsAgo age: TimeInterval) throws {
    try play.turn(first, tokens: tokensUnderTheMarks, reply: "M0-DONE", at: Date().addingTimeInterval(-age - 30))
    _ = play.pump(first)
    play.ownerPressesEnter(first, at: Date().addingTimeInterval(-age))
    // The ticks long since read that key, as `RotationService`'s did: a first read of it during a run would stop the run, as "You typed".
    _ = play.pump(first)
  }

  /// Rotate Now, on the tick after this one.
  private func rotateNow() async {
    await coordinator.observe(play.observation(of: first, owner: .rotateNow))
  }

  // MARK: The reproducers

  /// ⟲ Reproducer A: Rotate Now with no banner up. The banner it raises changes the height right before the first look. It stopped there, 0 turns, every time. A settled look already answered the
  /// Enter, so the look's blind moment says nothing, even a look that can never read again.
  func testAStatusEnterDoesNotStopRotateNowAtTheFirstLook() async throws {
    try statusRan(secondsAgo: 10)
    await tick(first)
    play.stopsReading(first)
    play.bannerChangesBeforeTheNextLook(first)
    await rotateNow()
    await tick(until: isRotated)
    let status = await coordinator.status
    XCTAssertNil(status.lastRollback)
    XCTAssertEqual(play.typed(into: first).count, 1, "one handoff request")
    let active = await activeGeneration()
    XCTAssertEqual(active, second.generation)
  }

  /// ⟲ Reproducer B: the first look passed, the handoff was written, the fresh session stood READY, and the last look stopped it, in the input lock's banner. Two real turns thrown away. It goes
  /// through now, with a box no look can read from the lock on.
  func testAStatusEnterDoesNotThrowAwayAFinishedHandoffAtTheLastLook() async throws {
    try statusRan(secondsAgo: 10)
    play.resizesAtTheLock = true
    play.readsNoMoreAtTheLock = true
    await tick(first)
    await rotateNow()
    await tick(until: isRotated)
    let status = await coordinator.status
    XCTAssertNil(status.lastRollback)
    XCTAssertEqual(play.ended, [first], "the old session ended, and the fresh one stands")
    let active = await activeGeneration()
    XCTAssertEqual(active, second.generation)
  }

  /// ⟲ Case C, the one the overnight run would meet, with a look that reads `.notSeen` after each banner: `/status`, a message Corc delivers past the mark, the notice, and a real rotation. Nobody
  /// clicks anything.
  func testTheOvernightCaseRotatesWithNoClick() async throws {
    play.settings = RotationTrigger(minimumNotice: 1)
    play.resizesAtTheLock = true
    play.bannerChangesBeforeTheNextLook(first)
    try statusRan(secondsAgo: 10)
    try play.corcTypesATurn(first, tokens: tokensPastTheMarks, reply: "M2-DONE")
    await tick(until: isRotated)
    let status = await coordinator.status
    XCTAssertNil(status.lastRollback)
    XCTAssertEqual(play.typed(into: first).count, 1, "one handoff request")
    let active = await activeGeneration()
    XCTAssertEqual(active, second.generation)
  }

  /// ⟲ Case C on Corc's turn alone: no look reads the box at any moment, so nothing but that turn, run to its end, answers the Enter.
  func testCorcsOwnTurnAnswersTheEnterWithNoLookAtAll() async throws {
    try statusRan(secondsAgo: 10)
    play.stopsReading(first)
    try play.corcTypesATurn(first, tokens: tokensPastTheMarks, reply: "M2-DONE")
    await tick(until: isRotated)
    let status = await coordinator.status
    XCTAssertNil(status.lastRollback)
    let active = await activeGeneration()
    XCTAssertEqual(active, second.generation)
  }

  /// ⟲ The wait itself. Output 1.5 s ago: quiet enough for the handoff request's own look (1 s), not for a settled note (3 s). So only this look can answer the Enter, and it falls in a banner's
  /// blind moment. It waits for the redraw, reads the box, and goes on.
  func testALookAcrossABannerWaitsForTheRedraw() async throws {
    try statusRan(secondsAgo: 10)
    play.outputCame(first, secondsAgo: 1.5)
    play.bannerChangesBeforeTheNextLook(first)
    await rotateNow()
    await tick(until: isRotated)
    let status = await coordinator.status
    XCTAssertNil(status.lastRollback)
  }

  // MARK: "Can't read" is never "empty"

  /// ⟲ The redraw never comes, and no look ever answered the Enter: the wait runs out and the run stops, in the Enter's own words. It never reads as an empty box.
  func testAWaitThatRunsOutFailsClosed() async throws {
    try statusRan(secondsAgo: 10)
    play.outputCame(first, secondsAgo: 1.5)
    play.redrawWindow = 10
    play.bannerChangesBeforeTheNextLook(first)
    let started = Date()
    await rotateNow()
    let status = await stoppedWithNoTick()
    XCTAssertEqual(status.lastRollback, .unseenEnter)
    XCTAssertLessThan(Date().timeIntervalSince(started), 3, "bounded")
    XCTAssertGreaterThan(Date().timeIntervalSince(started), 1.4, "it did wait")
    XCTAssertTrue(play.typed(into: first).isEmpty)
    XCTAssertTrue(play.launches.isEmpty)
  }

  // MARK: The true words (round 2)

  /// A run stopped by an Enter no look could answer, whose box can be read again now.
  private func stoppedByTheEnter() async throws {
    try statusRan(secondsAgo: 10)
    play.outputCame(first, secondsAgo: 1.5)
    play.redrawWindow = 10
    play.bannerChangesBeforeTheNextLook(first)
    await rotateNow()
    let status = await stoppedWithNoTick()
    XCTAssertEqual(status.lastRollback, .unseenEnter)
    play.redrawWindow = 0
  }

  /// ⟲ The false "You typed": a person who pressed nothing since the Enter. The box reads at its prompt again, and the stop keeps its true reason, in the banner too.
  func testAStopWithNoKeyIsNeverToldYouTyped() async throws {
    try await stoppedByTheEnter()
    await tick(first)
    XCTAssertEqual(play.observation(of: first).input, .atPrompt)
    let status = await coordinator.status
    XCTAssertEqual(status.lastRollback, .unseenEnter)
    let banner = RotationBanners.display(status, facts: RotationBannerFacts(percent: 40, mode: .automatic, provider: .codex), time: { _ in "" }).banner
    XCTAssertTrue(try XCTUnwrap(banner?.text).hasPrefix("You pressed Enter in this session"), "\(String(describing: banner?.text))")
  }

  /// ⟲ Try Again with the reading paused (live 20:46:51, 20:51:05): it took the banner away and started nothing, with no word. It starts, on the real reading the maker gives.
  func testTryAgainOnAPausedReadingStarts() async throws {
    try await stoppedByTheEnter()
    await tick(first)
    let paused = play.observation(of: first, owner: .tryAgain)
    XCTAssertEqual(paused.readingPause, .enterSinceLastCount)
    await coordinator.observe(paused)
    await tick(until: isRotated)
    let status = await coordinator.status
    XCTAssertNil(status.lastRollback)
    XCTAssertEqual(play.typed(into: first).count, 1, "one handoff request")
  }

  /// ⟲ A key really read since the run started: then it is true.
  func testAKeySinceTheRunStartedSaysYouTyped() async throws {
    try await stoppedByTheEnter()
    await tick(first)
    let sent = Date().addingTimeInterval(-4)
    play.ownerPressesEnter(first, at: sent)
    try play.turn(first, tokens: tokensUnderTheMarks, reply: "M1-DONE", at: sent.addingTimeInterval(0.1))
    await tick(first)
    await tick(first)
    XCTAssertEqual(play.observation(of: first).input, .atPrompt)
    let status = await coordinator.status
    XCTAssertEqual(status.lastRollback, .youTyped)
  }

  /// ⟲ A real draft at the first look, in a banner's blind moment: it stops before anything is typed, in true words.
  func testARealDraftAtTheFirstLookStops() async throws {
    try play.turn(first, tokens: tokensPastTheMarks, reply: "M2-DONE")
    _ = play.pump(first)
    try await Task.sleep(nanoseconds: 700_000_000)
    let atItsPrompt = play.observation(of: first)
    XCTAssertEqual(atItsPrompt.input, .atPrompt)
    play.ownerTypes(first, at: Date())
    play.bannerChangesBeforeTheNextLook(first)
    await coordinator.observe(atItsPrompt)
    let status = await stoppedWithNoTick()
    XCTAssertEqual(status.lastRollback, .unsentDraft)
    XCTAssertTrue(play.typed(into: first).isEmpty)
    XCTAssertTrue(play.launches.isEmpty)
  }

  /// ⟲ A real draft at the last look, with the Enter already answered and in the lock's blind moment: it stops, the fresh session goes, and the old one stands with the text in its box.
  func testARealDraftAtTheLastLookStops() async throws {
    try statusRan(secondsAgo: 10)
    await tick(first)
    play.resizesAtTheLock = true
    play.typesAtTheLock = true
    await rotateNow()
    await tick(until: hasStopped)
    let status = await coordinator.status
    XCTAssertEqual(status.lastRollback, .unsentDraft)
    XCTAssertEqual(play.typed(into: first).count, 1, "the handoff turn was spent, and nothing was typed over the draft")
    XCTAssertFalse(play.ended.contains(first), "the old session stands")
    let active = await activeGeneration()
    XCTAssertEqual(active, first.generation)
  }

  /// ⟲ A draft typed during the wait: the wait reads again, and it stops, in true words, with the Enter's words gone.
  func testADraftTypedDuringTheWaitStops() async throws {
    try statusRan(secondsAgo: 10)
    play.outputCame(first, secondsAgo: 1.5)
    play.typesDuringTheWait = true
    play.bannerChangesBeforeTheNextLook(first)
    await rotateNow()
    let status = await stoppedWithNoTick()
    XCTAssertEqual(status.lastRollback, .unsentDraft)
    XCTAssertTrue(play.typed(into: first).isEmpty)
    XCTAssertTrue(play.launches.isEmpty)
  }
}
