@testable import AgentSignalsCore
import AgentStateCore
import Foundation
import SessionAllocation
import SessionMessaging
import XCTest
@testable import OrchestrationCore

/// #63: on a fresh pane with the owner's draft in its box, a waiting message names the draft, not the first turn: the look at an empty box answers the first turn too, so the draft is the wait that stands.
/// What holds doesn't change: only what the row says.
final class DraftOverFirstTurnWordsTests: XCTestCase {
  private let agent = MessagingFixtures.recipient

  /// What the `✉` badge says of the next message, for a pane with these holds.
  private func words(_ provider: Provider, _ holds: [InjectionHold]) async throws -> String {
    let recipient = MessageRecipient.shown(pane: UUID(), agent: agent, provider: provider, holds: holds, automationHold: nil, tools: nil)
    let ledger = try await MessagingFixtures.ledger()
    try await MessagingFixtures.send("hello", in: ledger)
    guard case .wait(_, let hold) = DeliveryPlanner.next(for: recipient.status, in: await ledger.snapshot, now: Date()) else {
      XCTFail("no wait")
      return ""
    }
    return hold.description
  }

  /// ⟲ Fresh pane, draft, message: the draft's words, on Codex (the planner's own first-turn line) and on Claude. Mutant: the old rank, or the planner's fixed reason.
  func testAFreshPanesDraftIsTheShownWait() async throws {
    for provider in [Provider.codex, .claude] {
      for draft in [InjectionHold.userTyping, .userDraft] {
        let said = try await words(provider, [.firstTurnPending, draft])
        XCTAssertEqual(said, "you are typing in this session", "\(provider) \(draft)")
      }
    }
  }

  /// ⟲ An empty box keeps its words, and so does Deliver Now (its verdict carries no draft hold).
  func testTheFirstTurnWordsStandWithoutADraft() async throws {
    for provider in [Provider.codex, .claude] {
      let said = try await words(provider, [.firstTurnPending])
      XCTAssertEqual(said, "waiting for this session's first turn", "\(provider)")
    }
    let refused = DeliverNowCheck.of(deliverNowHolds: [.firstTurnPending], messageHolds: [.firstTurnPending, .userTyping])
    XCTAssertEqual(refused, .refused("Can't deliver now: waiting for this session's first turn."))
  }

  /// ⟲ A stronger wait still speaks first: an ended session over the draft.
  func testAnEndedSessionStillSpeaksFirst() async throws {
    let said = try await words(.claude, [.sessionEnded, .firstTurnPending, .userTyping])
    XCTAssertEqual(said, "the session isn't running")
  }

  /// ⟲ The decision is the same: the planner still waits for the message on Codex, and the status still says the first turn is unfinished.
  func testTheMessageStillWaits() async throws {
    let holds: [InjectionHold] = [.firstTurnPending, .userTyping]
    let recipient = MessageRecipient.shown(pane: UUID(), agent: agent, provider: .codex, holds: holds, automationHold: nil, tools: nil)
    XCTAssertFalse(recipient.status.hasFinishedFirstTurn)
    XCTAssertEqual(recipient.holds, holds)
  }
}
