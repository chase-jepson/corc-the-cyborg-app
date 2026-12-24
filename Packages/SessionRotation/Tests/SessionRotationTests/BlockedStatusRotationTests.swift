import AgentStateCore
import Foundation
import SessionAllocation
import XCTest
@testable import SessionRotation

/// Chase's ruling, 2026-11-12 (CT-266): a handoff that ends `STATUS: blocked` (the agent can't go on without the owner) gets a Done banner that stands until the owner's key, as `waiting` does.
/// After a night's run the morning shows which panes stopped and why.
final class BlockedStatusRotationTests: XCTestCase {
  private let blockedNote = "This session is blocked, so Corc didn't start the work. Check what stopped it, then tell it what to do."

  private func continues(in fixture: RotationFixture) async -> Int {
    await fixture.control.writtenLines.filter { $0.hasSuffix("Continue with the next step from the handoff.") }.count
  }

  private func rotated(_ account: Subscription, status word: String) async throws -> (RotationFixture, RotationStatus?) {
    let fixture = try await RotationFixture.make(account: account)
    fixture.turnEnds.setHandoff(.handoff(status: word))
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
    return (fixture, await fixture.runEnd())
  }

  /// ⟲ Mutant: `.blocked` back in the "no wait" arm. A blocked handoff leaves a plain 10 s banner and the pane sits idle.
  func testBlockedHandoffKeepsTheBannerUntilTheOwnersKey() async throws {
    for account in [Subscription.claudePersonal, .codexPersonal] {
      let (fixture, ended) = try await rotated(account, status: "blocked")
      XCTAssertEqual(ended?.phase, .rotated, "\(account)")
      XCTAssertEqual(ended?.isWaitingForOwner, true, "\(account)")
      XCTAssertEqual(ended?.launchNote, blockedNote, "\(account)")
      let continued = await continues(in: fixture)
      XCTAssertEqual(continued, 0, "\(account)")
      await fixture.coordinator.activity(.userInput, of: fixture.second)
      let typed = await fixture.coordinator.status
      XCTAssertFalse(typed.isWaitingForOwner, "\(account): the owner's key ends it")
    }
  }

  /// ⟲ The other words are unchanged: waiting keeps its words, done and working keep no wait.
  func testWaitingDoneAndWorkingAreUnchanged() async throws {
    let (_, waiting) = try await rotated(.codexPersonal, status: "waiting")
    XCTAssertEqual(waiting?.launchNote, "This session is waiting for you, so Corc didn't start the work. Tell it what to do.")
    XCTAssertEqual(waiting?.isWaitingForOwner, true)
    let (_, done) = try await rotated(.codexPersonal, status: "done")
    XCTAssertEqual(done?.isWaitingForOwner, false)
    XCTAssertNil(done?.launchNote)
    let (working, ended) = try await rotated(.codexPersonal, status: "working")
    XCTAssertEqual(ended?.isWaitingForOwner, false)
    let continued = await continues(in: working)
    XCTAssertEqual(continued, 1)
  }
}
