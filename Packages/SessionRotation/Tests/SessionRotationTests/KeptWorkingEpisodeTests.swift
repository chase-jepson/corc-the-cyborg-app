import AgentStateCore
import Foundation
import XCTest
@testable import SessionRotation

/// review-rq SHOULD-1 and SHOULD-2: what speaks of one rotation episode ends with it. "This session kept working after
/// its handoff" goes when no rotation is due any more, or on Cancel — never at a later, unrelated safe point; and
/// each episode that closed on a live reading counts, so a later pending rotation is news again (Q118).
final class KeptWorkingEpisodeTests: XCTestCase {
  private func keptWorking() async throws -> RotationFixture {
    let fixture = try await RotationFixture.make()
    fixture.turnEnds.setHandoff(.wentOnAfterItsReply)
    let first = await fixture.rotateFullyWithin()
    XCTAssertEqual(first?.lastRollback, .keptWorkingAfterHandoff)
    return fixture
  }

  /// ⟲ The reading drops (a live 20 %): no rotation is due, and the words go. A Rotate Now hours later reaches its
  /// safe point without them.
  func testTheWordsEndWhenNoRotationIsDue() async throws {
    let fixture = try await keptWorking()
    let quiet = await fixture.coordinator.observe(fixture.observation(fraction: 0.20))
    XCTAssertEqual(quiet.phase, .rolledBack)
    XCTAssertNil(quiet.lastRollback, "the old episode's words outlived it")
    fixture.clock.advance(by: 3 * 3600)
    let asked = await fixture.coordinator.observe(fixture.observation(fraction: 0.20, input: .busy("working"), owner: .rotateNow))
    XCTAssertEqual(asked.phase, .awaitingSafePoint)
    XCTAssertNil(asked.lastRollback)
  }

  /// ⟲ Cancel ends the episode: the words go with it.
  func testCancelEndsTheWords() async throws {
    let fixture = try await keptWorking()
    let cancelled = await fixture.coordinator.command(.cancel)
    XCTAssertNil(cancelled.lastRollback)
  }

  /// ⟲ While the rotation is still due, the words stay at its safe point.
  func testTheWordsStayWhileTheRotationIsDue() async throws {
    let fixture = try await keptWorking()
    let due = await fixture.coordinator.observe(fixture.observation(fraction: 0.95, input: .busy("working")))
    XCTAssertEqual(due.lastRollback, .keptWorkingAfterHandoff)
  }

  /// ⟲ An episode that closes on a live reading counts once; a quiet session counts nothing more, and a stale
  /// reading that drops the trigger closes none.
  func testClosedEpisodesCountOnlyLiveCloses() async throws {
    let fixture = try await RotationFixture.make()
    let notice = RotationTrigger(minimumNotice: 120)
    let pending = await fixture.coordinator.observe(fixture.observation(fraction: 0.75, settings: notice))
    XCTAssertEqual(pending.phase, .pending)
    XCTAssertEqual(pending.closedEpisodes, 0)
    let closed = await fixture.coordinator.observe(fixture.observation(fraction: 0.20, settings: notice))
    XCTAssertEqual(closed.closedEpisodes, 1)
    let quiet = await fixture.coordinator.observe(fixture.observation(fraction: 0.20, settings: notice))
    XCTAssertEqual(quiet.closedEpisodes, 1, "nothing was open")
    _ = await fixture.coordinator.observe(fixture.observation(fraction: 0.75, settings: notice))
    let stale = await fixture.coordinator.observe(fixture.observation(fraction: 0.75, confidence: .stale, settings: notice))
    XCTAssertEqual(stale.phase, .nominal)
    XCTAssertEqual(stale.closedEpisodes, 1, "a stale reading closes no episode")
  }

  /// ⟲ review-rq delta SHOULD-1, the probe: after the owner's `/compact` the meter has no number for a tick before it
  /// reads low. The episode that was pending still closes on that low live reading.
  func testAnEpisodeStillClosesAfterATickWithNoReading() async throws {
    let fixture = try await RotationFixture.make()
    let notice = RotationTrigger(minimumNotice: 120)
    let pending = await fixture.coordinator.observe(fixture.observation(fraction: 0.75, settings: notice))
    XCTAssertEqual(pending.phase, .pending)
    let blank = await fixture.coordinator.observe(fixture.observation(settings: notice))
    XCTAssertEqual(blank.closedEpisodes, 0, "no reading closes nothing")
    let low = await fixture.coordinator.observe(fixture.observation(fraction: 0.06, settings: notice))
    XCTAssertEqual(low.closedEpisodes, 1, "the pending episode closed on the low live reading")
    let again = await fixture.coordinator.observe(fixture.observation(fraction: 0.06, settings: notice))
    XCTAssertEqual(again.closedEpisodes, 1)
  }
}
