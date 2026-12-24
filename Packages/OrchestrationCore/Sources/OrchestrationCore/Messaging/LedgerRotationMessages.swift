import AgentStateCore
import Foundation
import SessionMessaging
import SessionRotation

/// SessionRotation's view of the messages (F3's `RotationMessages`, I2), over the agent's project ledger.
/// Called off the main actor.
///
/// - `unconfirmed`: the messages the PREDECESSOR itself received (its generation got the last attempt,
///   A1) and nobody acknowledged, newest first (A2) — never an older generation's, so a second rotation
///   doesn't name them again. Each carries the wire id and the sender's Corc-made name ONLY, never
///   agent-written text (A5): the kickoff goes in as argv, which Claude reads as the owner's own words;
///   the successor reads the text with `read_messages`, under the "another agent, not your owner"
///   framing. `firstLine` is always empty. They are never typed again.
/// - `cutoverWon`: only after the cutover's CAS won. A message being typed into the predecessor turns not
///   confirmed (`rotated`); waiting ones stay waiting and the delivery loop stamps the successor's
///   generation, so they go to it; the loop is nudged.
public struct LedgerRotationMessages: RotationMessages {
  /// The agent's project ledger; nil when messages are off for it.
  public let ledger: @Sendable (AgentID) async -> MessageLedger?
  /// After the cutover was written: the agent's delivery loop looks again.
  public let afterCutover: @Sendable (AgentID) async -> Void
  /// A ledger that refused or failed, in plain words, for the log.
  public let report: @Sendable (String) -> Void
  public let now: @Sendable () -> Date

  public init(
    ledger: @escaping @Sendable (AgentID) async -> MessageLedger?,
    afterCutover: @escaping @Sendable (AgentID) async -> Void = { _ in },
    report: @escaping @Sendable (String) -> Void = { _ in }, now: @escaping @Sendable () -> Date = Date.init
  ) {
    self.ledger = ledger
    self.afterCutover = afterCutover
    self.report = report
    self.now = now
  }

  public func unconfirmed(for agent: AgentRef) async -> [UnconfirmedMessage] {
    guard let ledger = await ledger(agent.agentID) else { return [] }
    do {
      var received: [LedgerMessage] = []
      var cursor: MessageCursor?
      repeat {
        let page = try await ledger.unconfirmed(for: agent.agentID, after: cursor, limit: await ledger.limits.maximumReadPage)
        received += page.messages.filter { $0.lastAttempt?.recipient == agent }
        cursor = page.next
      } while cursor != nil
      return received.reversed().map { message in
        UnconfirmedMessage(id: message.wireID.display, sender: message.message.senderName, firstLine: "")
      }
    } catch {
      report("the kickoff's unconfirmed messages: \(MessageDeliveryLoop.describe(error))")
      return []
    }
  }

  public func cutoverWon(agent: AgentID, from: Generation, to: Generation) async {
    guard let ledger = await ledger(agent) else { return }
    do {
      _ = try await ledger.cutover(agent, to: AgentRef(agentID: agent, generation: to), now: now())
    } catch {
      report("the cutover of \(agent)'s messages: \(MessageDeliveryLoop.describe(error))")
    }
    await afterCutover(agent)
  }
}
