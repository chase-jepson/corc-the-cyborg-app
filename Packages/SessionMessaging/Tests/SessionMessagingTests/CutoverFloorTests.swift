import AgentStateCore
import Foundation
import XCTest

@testable import SessionMessaging

/// I3, review-f2 A3: a won cutover records the successor's generation as the agent's floor, so nothing is
/// typed into the predecessor again — even while its pane is still the one shown, until adopt.
final class CutoverFloorTests: XCTestCase {
  /// ⟲ After cutover(1 → 2) the planner keeps a waiting message off generation 1 ("rotation in
  /// progress"), and a typing record for generation 1 is refused even when the caller says it is active.
  func testNoMessageGoesBelowTheFloor() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let message = try await send(ledger, from: team.alice, to: team.bob.name, book: team.book)
    let successor = makeAgent(team.bob.name, id: team.bob.agentID, generation: 2)

    _ = try await ledger.cutover(team.bob.agentID, to: successor.ref, now: t0.addingTimeInterval(1))

    let state = await ledger.snapshot
    XCTAssertEqual(state.floor(of: team.bob.agentID), gen(2))
    guard case .wait(_, .rotationInProgress) = DeliveryPlanner.next(for: ready(team.bob), in: state, now: t0) else {
      return XCTFail("the predecessor still gets the message")
    }
    let stale = MessageAttempt(message: try XCTUnwrap(state.message(message.id)), into: team.bob.ref, bodyNonce: .fresh())
    do {
      try await ledger.beginTyping(stale, activeGeneration: team.bob.ref.generation, now: t0.addingTimeInterval(2))
      XCTFail("a typing record below the floor was written")
    } catch DeliveryRefusal.staleGeneration {}
    guard case .type(let next) = DeliveryPlanner.next(for: ready(successor), in: state, now: t0) else {
      return XCTFail("the successor gets nothing")
    }
    try await ledger.beginTyping(next, activeGeneration: successor.ref.generation, now: t0.addingTimeInterval(3))
  }

  /// ⟲ The floor is a ledger event: it survives a reload, and a lower floor never lowers it.
  func testTheFloorIsStoredAndOnlyRises() throws {
    let agent = AgentID()
    let event = LedgerEvent(at: t0, change: .generationFloor(agent, gen(3)))
    XCTAssertEqual(try LedgerEvent.decode(try event.encoded(), revision: 1), event)
    let state = try MessageLedgerState.empty.applying([
      event, LedgerEvent(at: t0, change: .generationFloor(agent, gen(2))),
    ])
    XCTAssertEqual(state.floor(of: agent), gen(3))
  }

  /// A staged successor's send (a generation newer than the active one) says it hasn't taken over yet;
  /// a retired one's says it was replaced (B10).
  func testAStagedSuccessorsRefusedSendSaysItHasNotTakenOverYet() {
    XCTAssertEqual(
      SendRefusal.staleSender(sent: gen(3), active: gen(2)).description,
      "This session hasn't taken over from the one before it yet, so it can't send messages.")
    XCTAssertEqual(
      SendRefusal.staleSender(sent: gen(1), active: gen(2)).description,
      "This session has been replaced by a newer one, so it can't send messages.")
  }
}
