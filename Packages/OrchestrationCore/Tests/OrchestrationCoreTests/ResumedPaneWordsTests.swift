@testable import AgentSignalsCore
import AgentStateCore
import Foundation
import SessionAllocation
import SessionMessaging
import XCTest
@testable import OrchestrationCore

/// #89's words (`docs/evidence/codex-live-cx8b-2026-11-04.md` #12 and #23): "Waits: waiting for this session's first turn." on a relaunched pane whose conversation has many turns, and `list_sessions`' "codex, starting" for a pane at its prompt.
/// A fresh session's words stay. What holds doesn't change: only what the pane says of it.
final class ResumedPaneWordsTests: XCTestCase {
  private let agent = MessagingFixtures.recipient

  private func recipient(_ provider: Provider, _ holds: [InjectionHold], hasEarlierTurns: Bool) -> MessageRecipient {
    MessageRecipient.shown(pane: UUID(), agent: agent, provider: provider, holds: holds, hasEarlierTurns: hasEarlierTurns, automationHold: nil, tools: nil)
  }

  /// A ledger with one message waiting for the recipient.
  private func waiting() async throws -> MessageLedgerState {
    let ledger = try await MessagingFixtures.ledger()
    try await MessagingFixtures.send("hello", in: ledger)
    return await ledger.snapshot
  }

  /// What the `✉` badge says of the next message.
  private func words(_ provider: Provider, _ holds: [InjectionHold], hasEarlierTurns: Bool, file: StaticString = #filePath, line: UInt = #line) async throws -> String {
    let status = recipient(provider, holds, hasEarlierTurns: hasEarlierTurns).status
    let step = DeliveryPlanner.next(for: status, in: try await waiting(), now: Date())
    guard case .wait(_, let hold) = step else {
      XCTFail("no wait: \(step)", file: file, line: line)
      return ""
    }
    return hold.description
  }

  /// ⟲ The false sentence never shows on a session with earlier turns, on Codex or on Claude. Mutant: `hasEarlierTurns` not passed on, so it reads as a fresh session.
  func testAResumedPaneNeverSaysItsFirstTurn() async throws {
    for provider in [Provider.codex, .claude] {
      let said = try await words(provider, [.firstTurnPending], hasEarlierTurns: true)
      XCTAssertEqual(said, "Corc hasn't seen this session's input box yet. Show the pane if this stays", "\(provider)")
      XCTAssertFalse(said.contains("first turn"), "\(provider)")
    }
  }

  /// ⟲ Another hold beside it is the true reason, and it speaks: Stall A's words named a first turn over a screen Corc couldn't read. Mutant: the old rank.
  func testAResumedPaneSaysTheTrueReasonFirst() async throws {
    let cut = try await words(.codex, [.firstTurnPending, .codexScreenUnclear(.statusLineCut)], hasEarlierTurns: true)
    XCTAssertEqual(cut, "Corc can't tell which Codex conversation shows: the pane is too narrow for Codex's status line")
    let typing = try await words(.codex, [.firstTurnPending, .userTyping], hasEarlierTurns: true)
    XCTAssertEqual(typing, "you are typing in this session")
    let printing = try await words(.claude, [.firstTurnPending, .recentOutput], hasEarlierTurns: true)
    XCTAssertEqual(printing, "agent is working")
  }

  /// ⟲ A fresh session's words are true, and stay. Mutant: the new words for every session.
  func testAFreshSessionKeepsItsWords() async throws {
    for provider in [Provider.codex, .claude] {
      let said = try await words(provider, [.firstTurnPending], hasEarlierTurns: false)
      XCTAssertEqual(said, "waiting for this session's first turn", "\(provider)")
    }
    XCTAssertEqual(MessageReadiness.hold(for: [.firstTurnPending]), .waitingForFirstTurn)
  }

  /// ⟲ The words change, and nothing else does: a resumed pane with the hold is still held, by the loop and by Deliver Now. Mutant: `hasFinishedFirstTurn` true with no hold kept.
  func testTheHoldStands() async throws {
    let waiting = try await waiting()
    for provider in [Provider.codex, .claude] {
      let status = recipient(provider, [.firstTurnPending], hasEarlierTurns: true).status
      XCTAssertEqual(status.readiness, .hold(.inputBoxNotSeen), "\(provider)")
      let step = DeliveryPlanner.next(for: status, in: waiting, now: Date())
      guard case .wait = step else { return XCTFail("\(provider): \(step)") }
      let picked = try XCTUnwrap(waiting.messages(to: agent.agentID).first?.id)
      guard case .wait = DeliveryPlanner.next(for: status, in: waiting, now: Date(), deliverNow: picked) else { return XCTFail("\(provider): Deliver Now typed") }
      guard case .refused = DeliverNowCheck.of(recipient: recipient(provider, [.firstTurnPending], hasEarlierTurns: true), messageHolds: [.firstTurnPending]) else {
        return XCTFail("\(provider): Deliver Now's check passed")
      }
    }
    let clear = recipient(.codex, [], hasEarlierTurns: true).status
    XCTAssertEqual(clear.readiness, .ready, "with no hold it takes the message, as a fresh pane does")
  }

  /// ⟲ Deliver Now on a relaunched pane says what is true. Its own write kind never takes the look's answer to a first turn, so it holds until a turn of this launch whatever Corc saw:
  /// "Corc hasn't seen this session's input box yet. Show the pane if this stays" was false there, and a Show changed nothing. Its check and the loop's line after a click say the same.
  /// A fresh session keeps its words, and Deliver Now's logic doesn't change. Mutant: the hold's own words on this path.
  func testDeliverNowSaysThereWasNoTurnSinceTheRelaunch() async throws {
    let said = "this session hasn't had a turn since Corc started it. Its messages go in once Corc sees its empty input box, or after you send it a prompt"
    let message = try await MessagingFixtures.send("hi", in: try await MessagingFixtures.ledger())
    for provider in [Provider.codex, .claude] {
      XCTAssertEqual(
        DeliverNowCheck.of(recipient: recipient(provider, [.firstTurnPending], hasEarlierTurns: true), messageHolds: []), .refused("Can't deliver now: \(said)."), "\(provider)")
      XCTAssertEqual(
        DeliverNowCheck.of(recipient: recipient(provider, [.firstTurnPending], hasEarlierTurns: false), messageHolds: []),
        .refused("Can't deliver now: waiting for this session's first turn."), "\(provider)")
    }
    XCTAssertEqual(MessagingText.deliverNowProblem(.step(.waiting(message, .inputBoxNotSeen))), "Not delivered: \(said).")
    XCTAssertEqual(MessagingText.deliverNowProblem(.step(.waiting(message, .agentWorking))), "Not delivered: agent is working.")
    XCTAssertFalse(said.contains("Show"))
  }

  /// ⟲ The sender reads it about the recipient, never "this session", which would name its own.
  func testTheSenderReadsItAboutTheRecipient() {
    XCTAssertEqual(DeliveryHold.inputBoxNotSeen.senderDescription, "Corc hasn't seen the recipient's input box yet; the message goes in once it has")
  }

  /// ⟲ `list_sessions`: a pane at its idle box isn't "starting", though it has written no record since it started. One that shows no idle box still is. Every other state says what it said. Mutant: the idle box ignored.
  func testListSessionsSaysAReadyPaneIsAtItsPrompt() {
    XCTAssertEqual(MessagingText.statusWords(.starting, isIdleBoxShown: true), "at its prompt")
    XCTAssertEqual(MessagingText.statusWords(.starting, isIdleBoxShown: false), "starting")
    XCTAssertEqual(MessagingText.statusWords(nil, isIdleBoxShown: false), "starting")
    XCTAssertEqual(MessagingText.statusWords(.working, isIdleBoxShown: true), "working", "the box shows empty during a turn too: the record wins")
    XCTAssertEqual(MessagingText.statusWords(.exited, isIdleBoxShown: false), "ended")
  }

  /// ⟲ `.noScreen`: only a moment after a start, or a hidden successor: its words say so, and no longer speak of a screen a Codex pane no longer needs to reach.
  func testNoScreenSaysItIsStarting() {
    XCTAssertEqual(CodexScreenDoubt.noScreen.text, "this session is still starting")
    XCTAssertEqual(
      InjectionHold.codexScreenUnclear(.noScreen).text,
      "Corc can't tell which Codex conversation is on screen: this session is still starting. It holds its messages until it can.")
  }
}
