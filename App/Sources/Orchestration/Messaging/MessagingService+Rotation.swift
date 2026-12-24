import AgentStateCore
import CommandOSShell
import Foundation
import OrchestrationCore
import SessionMessaging
import SessionRotation

/// F3's view of the messages (SessionRotation's `RotationMessages`, I2): the kickoff's unconfirmed
/// messages and the won cutover, over the agent's project ledger (OrchestrationCore's
/// `LedgerRotationMessages`). F3's `RotationMessagesProviding` names this property; the one-line
/// conformance lands when both lanes are on main.
extension MessagingService {
  var rotationMessages: any RotationMessages {
    let log = Self.log
    return LedgerRotationMessages(
      ledger: { [weak self] agent in await self?.ledger(ofRotatingAgent: agent) },
      afterCutover: { [weak self] agent in await self?.kick(agent) },
      report: { problem in log.error("rotation messages: \(problem, privacy: .public)") })
  }

  /// The project ledger of `agent`, opened if need be; nil when this process doesn't write messages.
  private func ledger(ofRotatingAgent agent: AgentID) async -> MessageLedger? {
    guard mode == .serving,
      let root = hub.launcher?.sessions().map(\.record).first(where: { $0.agent.agentID == agent })?.project.url
    else { return nil }
    let key = await OwnThread.run { ProjectKey(projectRoot: root) }
    guard case .success = await ledger(for: key) else { return nil }
    return writingLedger(key)
  }
}
