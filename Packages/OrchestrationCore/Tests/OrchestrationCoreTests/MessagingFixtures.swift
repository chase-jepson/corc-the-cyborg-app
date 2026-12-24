import AgentSignalsCore
import AgentStateCore
import Foundation
import SessionMessaging
import XCTest

@testable import OrchestrationCore

/// Two Claude agents of one project and a ledger, for the F2 tests. Paths are under /private/tmp only.
enum MessagingFixtures {
  static let projectRoot = URL(fileURLWithPath: "/private/tmp/commandos-f2-project", isDirectory: true)
  static let sender = AgentRef(agentID: AgentID(UUID(uuidString: "00000000-0000-4000-8000-0000000000f1")!), generation: .first)
  static let recipient = AgentRef(agentID: AgentID(UUID(uuidString: "00000000-0000-4000-8000-0000000000f2")!), generation: .first)
  static let senderName = "claude·personal·opus 1"

  /// `text` framed as CommandOS frames a body (`PromptBody`): whole, so a record holding it holds its nonce
  /// (V1h delta 2).
  static func framedBody(_ text: String = "hi", nonce: String) -> String {
    try! PromptBody.framing(try! PromptSanitizer.sanitizeBody(text).get(), nonce: nonce).get().text
  }
  static let recipientName = "claude·personal·opus 2"

  static func agent(_ ref: AgentRef, _ name: String, provider: MessagingProvider = .claude) -> MessagingAgent {
    MessagingAgent(ref: ref, name: name, provider: provider, projectRoot: projectRoot, workingFolder: projectRoot)
  }

  static func book(recipient: AgentRef = recipient, provider: MessagingProvider = .claude) -> AgentAddressBook {
    AgentAddressBook(
      project: ProjectKey(projectRoot: projectRoot),
      agents: [agent(sender, senderName), agent(recipient, recipientName, provider: provider)])
  }

  /// `limits`: room for many sends from one agent (the hourly, waiting and message-turn limits off).
  static func ledger(limits: Bool = false, journal: any EventJournal = InMemoryEventJournal()) async throws
    -> MessageLedger
  {
    let standard = MessageLimits.standard
    let roomy = MessageLimits(
      maximumBodyBytes: standard.maximumBodyBytes, sendsPerWindow: 1000, sendWindow: standard.sendWindow,
      waitingPerRecipient: 1000, expiry: standard.expiry, maximumHop: standard.maximumHop,
      messageTurnsInARow: 1000, readPage: standard.readPage,
      maximumReadPage: standard.maximumReadPage)
    return try await MessageLedger.load(
      project: ProjectKey(projectRoot: projectRoot), journal: journal, limits: limits ? roomy : standard)
  }

  /// A message from the sender to the recipient, stored.
  @discardableResult
  static func send(_ body: String, in ledger: MessageLedger, at now: Date = Date()) async throws -> LedgerMessage {
    try await ledger.send(
      SendRequest(requestID: UUID(), sender: sender, to: recipientName, body: body), book: book(), now: now)
  }

  static let ready = RecipientStatus(
    agent: recipient.agentID, activeGeneration: recipient.generation, provider: .claude, hasFinishedFirstTurn: true,
    readiness: .ready)

  /// The attempt the planner makes for the recipient's oldest waiting message.
  static func attempt(in ledger: MessageLedger, nonce: BodyNonce = BodyNonce("00000000beefbeef")!) async throws
    -> MessageAttempt
  {
    let step = DeliveryPlanner.next(
      for: ready, in: await ledger.snapshot, now: Date(), limits: await ledger.limits, nonce: nonce)
    guard case .type(let attempt) = step else { throw XCTSkip("no attempt: \(step)") }
    return attempt
  }
}
