import AgentStateCore
import Foundation
import SessionAllocation
import XCTest
@testable import SessionRotation

/// review-f2's delta, pinned in F3: F2's ledger sets a generation floor at `cutoverWon` (typing below it
/// is refused), which is safe only if the rotation calls `RotationMessages.cutoverWon` after the cutover
/// CAS WON — never on a lost or unknown outcome, never on a rollback — and exactly once.
final class CutoverWonTimingTests: XCTestCase {
  /// ⟲ A won CAS: called exactly once, after the journal's cutover record.
  func testAWonCutoverMovesTheMessagesExactlyOnce() async throws {
    let fixture = try await RotationFixture.make()

    let status = await fixture.rotateFully()

    XCTAssertEqual(status.phase, .rotated)
    await expectEqual(await fixture.log.count(prefix: "messages.cutoverWon"), 1)
    let cutover = try await unwrap(await fixture.log.index(of: "journal:cutoverWon"))
    let moved = try await unwrap(await fixture.log.index(of: "messages.cutoverWon"))
    XCTAssertLessThan(cutover, moved)
  }

  /// ⟲ A CAS the journal did not record (another writer won, or the write was dropped): never called.
  func testALostCutoverNeverMovesTheMessages() async throws {
    let fixture = try await RotationFixture.make { FaultJournal(inner: $0, trigger: "cutoverWon", fault: .drop) }

    let status = await fixture.rotateFully()

    XCTAssertEqual(status.lastRollback, .lostCutover)
    await expectEqual(await fixture.log.count(prefix: "messages.cutoverWon"), 0)
  }

  /// ⟲ A cutover whose outcome nobody can read: never called (launch recovery decides).
  func testAnUnknownCutoverOutcomeNeverMovesTheMessages() async throws {
    let fixture = try await RotationFixture.make {
      FaultJournal(inner: $0, trigger: "cutoverWon", fault: .failBlind(.ioFailed(path: "/private/tmp/x/lineage.log", code: 5)))
    }

    let status = await fixture.rotateFully()

    XCTAssertNotNil(status.automationOff)
    await expectEqual(await fixture.log.count(prefix: "messages.cutoverWon"), 0)
  }

  /// A rollback before the cutover: never called.
  func testARollbackNeverMovesTheMessages() async throws {
    let fixture = try await RotationFixture.make()
    fixture.turnEnds.setFirst(.reply("I read it."))

    let status = await fixture.rotateFully()

    XCTAssertEqual(status.phase, .rolledBack)
    await expectEqual(await fixture.log.count(prefix: "messages.cutoverWon"), 0)
  }
}
