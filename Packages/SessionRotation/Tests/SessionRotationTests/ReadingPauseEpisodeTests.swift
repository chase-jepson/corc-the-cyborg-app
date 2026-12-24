import AgentStateCore
import Foundation
import XCTest
@testable import SessionRotation

/// R1: a reading that can't say the session's size until the next turn's count says nothing of whether a rotation is still due. What the owner clicked stands. The whole way, with an Enter,
/// is `CodexRotationEndToEndTests`; this is the coordinator's own answer to each pause.
final class ReadingPauseEpisodeTests: XCTestCase {
  private let notice = RotationTrigger(minimumNotice: 120)

  private func heldByNotNow(_ fixture: RotationFixture) async {
    await fixture.coordinator.observe(fixture.observation(fraction: 0.75, settings: notice))
    await fixture.coordinator.observe(fixture.observation(fraction: 0.75, owner: .notNow, settings: notice))
    let held = await fixture.coordinator.status
    XCTAssertEqual(held.wait, .heldByOwner)
  }

  private func isHeldAt75(_ fixture: RotationFixture) async -> Bool {
    await fixture.coordinator.observe(fixture.observation(fraction: 0.75, settings: notice))
    return await fixture.coordinator.status.wait == .heldByOwner
  }

  /// ⟲ Mutants: the owner's /compact ending the episode, and leaving the banner up. Its size shows only at the next turn, so what the owner clicked stands. But it did shrink the session
  /// (Q117: it makes nothing due), so the pending banner's words no longer hold, and the banner goes until a count says otherwise.
  func testAnOwnersCompactKeepsTheEpisodeAndTakesTheBannerDown() async throws {
    let fixture = try await RotationFixture.make(account: .codexPersonal)
    await heldByNotNow(fixture)
    await fixture.coordinator.observe(fixture.observation(settings: notice, readingPause: .compactedNoNumberYet))
    let compacted = await fixture.coordinator.status
    XCTAssertEqual(compacted.phase, .nominal)
    XCTAssertNil(compacted.wait)
    let isHeld = await isHeldAt75(fixture)
    XCTAssertTrue(isHeld, "a count at 75 % after it: Not Now still holds")
  }

  /// ⟲ Mutant: any missing reading keeping the episode. With no pause it ends as it did, which is Claude's result: its panes never pause. (A reading gone stale reaches this arm too. That is
  /// older than the pause, and it is listed in docs/evidence/codex-rotation-cx8-2026-11-04.md.)
  func testNoPauseEndsTheEpisodeAsBefore() async throws {
    let fixture = try await RotationFixture.make()
    await heldByNotNow(fixture)
    await fixture.coordinator.observe(fixture.observation(settings: notice))
    let isHeld = await isHeldAt75(fixture)
    XCTAssertFalse(isHeld)
  }

  /// ⟲ Mutants: an owner's click that looks dead in an Enter's pause. Pending, `/status`, Not Now or Cancel: the click is kept, so the badge shows at once, with no count needed.
  func testNotNowAndCancelShowAtOnceInAnEnterPause() async throws {
    for command: OwnerCommand in [.notNow, .cancel] {
      let fixture = try await RotationFixture.make(account: .codexPersonal)
      await fixture.coordinator.observe(fixture.observation(fraction: 0.75, settings: notice))
      await fixture.coordinator.observe(fixture.observation(settings: notice, readingPause: .enterSinceLastCount))
      let before = await fixture.coordinator.status
      guard case .notice? = before.wait else { return XCTFail("\(command): \(before)") }
      await fixture.coordinator.observe(fixture.observation(owner: command, settings: notice, readingPause: .enterSinceLastCount))
      let after = await fixture.coordinator.status
      XCTAssertEqual(after.phase, .pending, "\(command)")
      XCTAssertEqual(after.wait, .heldByOwner, "\(command)")
    }
  }

  /// ⟲ Mutant: a forced rotation shown as held. Not Now holds only below the forced mark: at 90 % the click changes nothing, in a pause as with a count, so the banner says what it said.
  func testAForcedRotationStaysAsItWasInAnEnterPause() async throws {
    let fixture = try await RotationFixture.make(account: .codexPersonal)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95, settings: notice))
    let shown = await fixture.coordinator.status
    guard case .notice? = shown.wait else { return XCTFail("\(shown)") }
    await fixture.coordinator.observe(fixture.observation(owner: .notNow, settings: notice, readingPause: .enterSinceLastCount))
    let after = await fixture.coordinator.status
    XCTAssertEqual(after.wait, shown.wait)
  }

  /// ⟲ Mutants: Rotation Off and Don't Rotate This Session each leaving the banner up. Set during an Enter's pause, nothing will rotate, so "a fresh session takes over" isn't true: the banner goes at once.
  /// The episode stands, as for any pause.
  func testRotationOffOrOptingOutInAnEnterPauseTakesTheBannerDown() async throws {
    let off = RotationTrigger(minimumNotice: 120, mode: .off)
    for (settings, isOptedOut) in [(off, false), (notice, true)] {
      let fixture = try await RotationFixture.make(account: .codexPersonal)
      await fixture.coordinator.observe(fixture.observation(fraction: 0.75, settings: notice))
      await fixture.coordinator.observe(fixture.observation(settings: notice, readingPause: .enterSinceLastCount))
      await fixture.coordinator.observe(fixture.observation(settings: settings, readingPause: .enterSinceLastCount, isOptedOut: isOptedOut))
      let after = await fixture.coordinator.status
      XCTAssertEqual(after.phase, .nominal, "off \(settings.mode), opted out \(isOptedOut)")
      XCTAssertNil(after.wait, "off \(settings.mode), opted out \(isOptedOut)")
    }
  }

  /// ⟲ Mutant: a pause keeping the episode while a goal drives. A session with a counted compaction whose goal drives it now compacts by itself, and that ends the episode on any reading (G3). What it reads
  /// is a compaction the fold counted: one in a goal's own turn never is.
  func testACountedCompactionWhileAGoalDrivesEndsTheEpisode() async throws {
    let fixture = try await RotationFixture.make(account: .codexPersonal)
    await heldByNotNow(fixture)
    await fixture.coordinator.observe(
      fixture.observation(settings: notice, work: GenerationWork(turns: 1, workingTime: 0, compacted: true), isGoalDriven: true, readingPause: .compactedNoNumberYet))
    let compacting = await fixture.coordinator.status
    XCTAssertTrue(compacting.isGoalCompacting)
    let isHeld = await isHeldAt75(fixture)
    XCTAssertFalse(isHeld)
  }
}
