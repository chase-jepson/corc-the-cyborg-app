import AgentSignalsCore
import AgentStateCore
import Foundation
import OrchestrationCore
import SessionMessaging
import SessionRotation

/// The delivery loop's view of this app (core-three F2 #2): the panes the grid shows, each agent's one
/// arbiter, and the one injector. Glue only; the loop is OrchestrationCore's `MessageDeliveryLoop`.
///
/// - A recipient is the SHOWN pane that runs the agent's newest generation: a tracker record, never a
///   staged hidden successor (review-i1c N-C), never a pane being retired.
/// - Its status is the signals service's verdict for the write kind, held besides by what automation may
///   do for the agent (reads only → nothing typed, MED-6).
/// - A write goes through `PaneInjector` only, and only while the pane still runs that generation.
@MainActor
final class AppMessageDeliveryPanes: MessageDeliveryPanes {
  private unowned let hub: AgentAutomationHub
  private let registry: AgentAutomationRegistry

  init(hub: AgentAutomationHub, registry: AgentAutomationRegistry) {
    self.hub = hub
    self.registry = registry
  }

  func recipient(_ agent: AgentID, kind: WriteKind) async -> MessageRecipient? {
    guard let pane = Self.watchedPane(of: agent, hub: hub),
      let verdict = hub.signals.verdict(pane: pane.id, kind: kind)
    else { return nil }
    return Self.recipient(pane, holds: verdict.holds, hub: hub)
  }

  /// `pane` as a recipient with its verdict's `holds`, held besides by what automation may do for its agent
  /// (reads only, MED-6) and by a launch without Corc's message tools (review-cx S3, D1). The one place
  /// the loop and Deliver Now's availability and confirm build it (review-cxw R4).
  static func recipient(_ pane: AgentSessionRecord, holds: [InjectionHold], hub: AgentAutomationHub) -> MessageRecipient {
    MessageRecipient.shown(
      pane: pane.id, agent: pane.agent, provider: pane.subscription.provider, holds: holds, hasEarlierTurns: pane.resumesConversation,
      automationHold: hub.automationUse(of: pane.agent).reason, tools: hub.planner.messageToolsNote(pane.agent),
      isSubAgentDoubtLetGo: hub.signals.monitor(of: pane.id)?.isCodexSubAgentDoubtLetGo ?? false,
      screen: pane.subscription.provider == .codex ? hub.signals.screen(of: pane.id) : nil)
  }

  func arbiter(for agent: AgentID) async -> AgentAutomationArbiter {
    await registry.arbiter(for: agent)
  }

  func write(
    _ write: AutomationWrite, into pane: UUID, of agent: AgentRef, lease: AutomationLease,
    writeAhead: any AutomationWriteAhead
  ) async -> AutomationWriteOutcome {
    guard Self.shownPane(of: agent.agentID, hub: hub)?.id == pane, hub.signals.agent(of: pane) == agent else {
      return .notWritten("The session changed before Corc could type the message.")
    }
    return await hub.injector.inject(write, into: pane, lease: lease, writeAhead: writeAhead)
  }

  /// `agent`'s shown pane, only while the signals service watches that same generation in it: where the
  /// loop delivers, and so where Deliver Now's check looks (review-cxr).
  static func watchedPane(of agent: AgentID, hub: AgentAutomationHub) -> AgentSessionRecord? {
    guard let pane = shownPane(of: agent, hub: hub), hub.signals.agent(of: pane.id) == pane.agent else { return nil }
    return pane
  }

  /// The shown pane of `agent`'s newest generation, if the tracker has one that is not being retired.
  static func shownPane(of agent: AgentID, hub: AgentAutomationHub) -> AgentSessionRecord? {
    guard let launcher = hub.launcher else { return nil }
    return launcher.sessions().map(\.record)
      .filter { $0.agent.agentID == agent && !launcher.isRetiring($0.id) }
      .max { $0.agent.generation < $1.agent.generation }
  }
}

/// What the bridge handler asks of this app (F2 #1): the caller's project, its live agents and their
/// states, and a nudge after a send. Called on the bridge's own queue: the records are read on the main
/// actor, the address book (its project keys read the disk) is built off it.
final class AppMessagingDirectory: MessagingCallDirectory {
  private let service: MessagingService

  init(service: MessagingService) {
    self.service = service
  }

  func project(of caller: AgentRef) async -> MessagingProjectAccess {
    let facts = await service.callFacts(for: caller)
    switch facts {
    case .off(let reason): return .off(reason)
    case .unknownCaller: return .unknownCaller
    case .agents(let projectRoot, let agents, let statuses, let holds):
      let project = ProjectKey(projectRoot: projectRoot)
      switch await service.ledger(for: project) {
      case .failure(let problem): return .off(problem.description)
      case .success(let ledger):
        if await ledger.isReadOnly { return .off(MessagingText.readOnly) }
        let book = AgentAddressBook(project: project, agents: agents.map(\.messagingAgent))
        return .open(MessagingProject(ledger: ledger, book: book, statuses: statuses, holds: holds))
      }
    }
  }

  func stored(_ message: LedgerMessage) async {
    await service.kick(message.recipient)
  }
}

/// One live agent pane, read on the main actor; its `MessagingAgent` is built where the disk may be read.
struct MessagingAgentFacts: Sendable {
  let ref: AgentRef
  let name: String
  let provider: MessagingProvider
  let projectRoot: URL
  let workingFolder: URL

  init(_ record: AgentSessionRecord) {
    ref = record.agent
    name = record.name
    provider = MessagingProvider(record.subscription.provider)
    projectRoot = record.project.url
    workingFolder = URL(fileURLWithPath: record.launchDirectory, isDirectory: true)
  }

  var messagingAgent: MessagingAgent {
    MessagingAgent(ref: ref, name: name, provider: provider, projectRoot: projectRoot, workingFolder: workingFolder)
  }
}

/// What a tool call's caller has, as the main actor sees it.
enum MessagingCallFacts: Sendable {
  case off(String)
  case unknownCaller
  case agents(projectRoot: URL, [MessagingAgentFacts], statuses: [AgentID: String], holds: [AgentID: DeliveryHold])
}
