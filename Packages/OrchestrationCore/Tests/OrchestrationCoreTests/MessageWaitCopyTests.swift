import AgentBridgeCore
import AgentSignalsCore
import AgentStateCore
import Foundation
import SessionAllocation
import SessionMessaging
import XCTest

@testable import OrchestrationCore

/// A handoff request left in a recipient's input box can outlive the rotation that wrote it.
final class MessageWaitCopyTests: XCTestCase {
  private let words = "Corc's handoff request is in the recipient's input box. Clear it to allow automatic delivery when the session is ready."

  private actor Directory: MessagingCallDirectory {
    let projectAccess: MessagingProjectAccess
    init(_ project: MessagingProject) { projectAccess = .open(project) }
    func project(of caller: AgentRef) async -> MessagingProjectAccess { projectAccess }
    func stored(_ message: LedgerMessage) async {}
  }

  func testAWaitingMessageNamesTheLeftoverRequestForBothProviders() async throws {
    for provider: Provider in [.claude, .codex] {
      let ledger = try await MessagingFixtures.ledger()
      let message = try await MessagingFixtures.send("hello", in: ledger)
      let recipient = MessageRecipient.shown(
        pane: UUID(), agent: MessagingFixtures.recipient, provider: provider,
        holds: [.ownWriteInBox(.handoffRequest)], automationHold: nil, tools: nil)
      let hold = DeliveryHold.other(words)
      XCTAssertEqual(recipient.status.readiness, .hold(hold), "\(provider)")
      XCTAssertEqual(recipient.holds, [.ownWriteInBox(.handoffRequest)], "\(provider)")
      let step = DeliveryPlanner.next(for: recipient.status, in: await ledger.snapshot, now: Date())
      guard case .wait(let queued, let waitingHold) = step else { return XCTFail("\(provider): \(step)") }
      XCTAssertEqual(queued.id, message.id)
      XCTAssertEqual(waitingHold, hold)
      XCTAssertEqual(MessagingText.badgeHelp(waiting: 1, hold: waitingHold), "1 message waits: \(words)")
      XCTAssertEqual("Waits: \(waitingHold).", "Waits: \(words)")
      let project = MessagingProject(
        ledger: ledger, book: MessagingFixtures.book(provider: MessagingProvider(provider)),
        holds: [message.recipient: waitingHold])
      let handler = MessagingBridgeHandler(directory: Directory(project))
      let result = await handler.handle(BridgeCall(
        operation: .messageStatus(id: message.wireID.display), caller: MessagingFixtures.sender, requestID: UUID()))
      guard case .success(.status(let sender)) = result else { return XCTFail("\(provider): \(result)") }
      XCTAssertEqual(sender.state, .waiting)
      XCTAssertEqual(sender.detail, String(words.dropLast()), "\(provider)")
    }
  }

  func testTheRequestReasonKeepsItsRankAndOtherWritesKeepTheirWords() {
    let request = InjectionHold.ownWriteInBox(.handoffRequest)
    XCTAssertEqual(MessageReadiness.hold(for: [.agentWorking, request]), .other(words))
    XCTAssertEqual(MessageReadiness.hold(for: [request, .breakerOpen("uncertain")]), .inputUnconfirmed)
    XCTAssertEqual(MessageReadiness.hold(for: [request, .rotationHold]), .rotationInProgress)
    XCTAssertEqual(MessageReadiness.hold(for: [request, .userDraft]), .other(words))
    for kind: WriteKind in [.message, .continuePrompt, .limitContinue, .deliverNow] {
      let other = InjectionHold.ownWriteInBox(kind)
      XCTAssertEqual(MessageReadiness.hold(for: [other]), .other(other.text))
      XCTAssertEqual(other.text, "Corc's message is in this session's box. Press Enter to send it, or clear the box.")
    }
    XCTAssertEqual(request.text, "Corc's handoff request is in this session's box. Erase it, and the rotation goes on.")
    XCTAssertEqual(
      DeliverNowCheck.of(deliverNowHolds: [], messageHolds: [request, .breakerOpen("uncertain")]),
      .confirm([MessagingText.leftoverGoesToo]), "a confirmed manual delivery can include the leftover request")
  }
}
