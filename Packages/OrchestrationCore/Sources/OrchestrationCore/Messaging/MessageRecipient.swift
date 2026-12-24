import AgentSignalsCore
import AgentStateCore
import Foundation
import SessionAllocation
import SessionMessaging

/// A recipient as the delivery loop sees it now: the shown pane that runs the agent's active generation
/// and its status for one write kind (core-three F2 #2). A staged hidden successor is never one (I22,
/// review-i1c N-C): only a pane the grid or the tracker shows gets a message.
public struct MessageRecipient: Sendable, Equatable {
  public let pane: UUID
  public let agent: AgentRef
  public let status: RecipientStatus
  /// Every hold of the verdict, in its order: what Deliver Now checks again right before it types (B13).
  public let holds: [InjectionHold]
  /// Corc let go of its doubt about a Codex sub-agent here (`CodexSubAgentDoubt`): a message that goes now goes for that, and its row says so.
  public let isSubAgentDoubtLetGo: Bool

  public init(pane: UUID, agent: AgentRef, status: RecipientStatus, holds: [InjectionHold] = [], isSubAgentDoubtLetGo: Bool = false) {
    self.pane = pane
    self.agent = agent
    self.status = status
    self.holds = holds
    self.isSubAgentDoubtLetGo = isSubAgentDoubtLetGo
  }

  /// The pane runs `agent` and its injection verdict for this write kind is `verdict`.
  public init(pane: UUID, agent: AgentRef, provider: Provider, verdict: InjectionVerdict) {
    self.init(
      pane: pane, agent: agent, status: MessageReadiness.status(agent: agent, provider: provider, verdict: verdict),
      holds: verdict.holds)
  }

  /// The recipient for a shown pane that runs `agent`, its verdict's `holds` for this write kind in. A pane
  /// automation may only read (`automationHold`, MED-6), or a Codex pane launched without Corc's
  /// message tools (`tools`, review-f2 B11, review-cx S3), holds every message with its true reason —
  /// Deliver Now too: a preface that names commandos send_message is never typed where those
  /// tools are missing or are the user's own. `hasEarlierTurns`: it resumed a conversation (`AgentSessionRecord.resumesConversation`).
  public static func shown(
    pane: UUID, agent: AgentRef, provider: Provider, holds: [InjectionHold], hasEarlierTurns: Bool = false, automationHold: String?,
    tools: MessageToolsNote?, isSubAgentDoubtLetGo: Bool = false, screen: PaneScreen? = nil
  ) -> MessageRecipient {
    guard let reason = automationHold ?? MessagingText.noMessageToolsHold(tools) else {
      return MessageRecipient(
        pane: pane, agent: agent, status: MessageReadiness.status(agent: agent, provider: provider, holds: holds, hasEarlierTurns: hasEarlierTurns, screen: screen),
        holds: holds, isSubAgentDoubtLetGo: isSubAgentDoubtLetGo)
    }
    return MessageRecipient(
      pane: pane, agent: agent,
      status: RecipientStatus(
        agent: agent.agentID, activeGeneration: agent.generation, provider: MessagingProvider(provider),
        hasFinishedFirstTurn: true, readiness: .hold(.other(reason))))
  }
}

/// The injection verdict (AgentSignalsCore) in the delivery loop's terms (SessionMessaging): ready, or the
/// one hold the `✉` badge's hover names (§5). Pure.
public enum MessageReadiness {
  public static func status(agent: AgentRef, provider: Provider, verdict: InjectionVerdict) -> RecipientStatus {
    status(agent: agent, provider: provider, holds: verdict.holds)
  }

  /// `holds`: the verdict's, in its order; none allows the write. `screen` supplies display evidence only; it never replaces a verdict hold. `hasEarlierTurns`: the pane resumed a conversation (#89). Its wait is the same: `firstTurnPending` still holds, so the status stays a hold. Only what it says differs: "this
  /// session's first turn" is false of a conversation with turns, and any other hold in the list is the truer reason.
  public static func status(agent: AgentRef, provider: Provider, holds: [InjectionHold], hasEarlierTurns: Bool = false, screen: PaneScreen? = nil) -> RecipientStatus {
    RecipientStatus(
      agent: agent.agentID, activeGeneration: agent.generation, provider: MessagingProvider(provider),
      hasFinishedFirstTurn: hasEarlierTurns || !holds.contains(.firstTurnPending),
      readiness: hold(for: holds, hasEarlierTurns: hasEarlierTurns, screen: screen).map(DeliveryReadiness.hold) ?? .ready)
  }

  /// No shown pane runs the agent now (it is starting, relaunching, or Corc restarted): its
  /// messages wait for its next live generation.
  public static func notRunning(_ agent: AgentID, provider: Provider = .claude) -> RecipientStatus {
    RecipientStatus(
      agent: agent, activeGeneration: nil, provider: MessagingProvider(provider), hasFinishedFirstTurn: false,
      readiness: .hold(.notRunning))
  }

  /// The hold the badge names: the most telling of the verdict's holds, or nil when it allows the write. While Codex's screen reads unclear or shows another conversation, Corc can't see its
  /// input box, so it can't say the owner is typing: that reason comes first (headed-89 U4: a message held 80-105 s with an empty box said "you are typing", and the cut status row was the
  /// hold). Where the box can be read, typing still comes first. Words only: what holds doesn't change.
  public static func hold(for holds: [InjectionHold], hasEarlierTurns: Bool = false, screen: PaneScreen? = nil) -> DeliveryHold? {
    let isBoxUnseen = holds.contains(where: hidesCodexBox)
    let hasFirstTurnHold = holds.contains(.firstTurnPending)
    return holds.map { hold in
      if hasEarlierTurns, hold == .firstTurnPending { return (rank: Self.lastRank, hold: DeliveryHold.inputBoxNotSeen) }
      if isBoxUnseen, hold == .userTyping || hold == .userDraft { return (rank: Self.typingUnseenRank, hold: DeliveryHold.userTyping) }
      // A first-turn hold beside the owner's draft (#63): a message's look at an empty box answers the first turn too, so the draft is the wait that stands. Words only.
      if hasFirstTurnHold, hold == .userTyping || hold == .userDraft { return (rank: Self.draftOverFirstTurnRank, hold: DeliveryHold.userTyping) }
      return rankedHold(hold, screen: screen)
    }.min { $0.rank < $1.rank }?.hold
  }

  /// Codex's screen holds that keep Corc from its input box: a look that can't tell which conversation shows, or one that shows a sub-agent's.
  private static func hidesCodexBox(_ hold: InjectionHold) -> Bool {
    switch hold {
    case .codexScreenUnclear, .codexSubAgentShown: true
    default: false
    }
  }

  /// Past every other hold.
  private static let lastRank: Double = 14
  /// Typing while Corc can't see the box: right after the screen's own holds (9).
  private static let typingUnseenRank: Double = 10
  /// The owner's draft beside a first-turn hold: just above the first turn's own rank (6), below an ended session (5).
  private static let draftOverFirstTurnRank: Double = 5.5

  /// A limit or a full context first (nothing is typed there for a long while), then what stops every
  /// write, then what one turn end clears.
  private static func rankedHold(_ hold: InjectionHold, screen: PaneScreen?) -> (rank: Double, hold: DeliveryHold) {
    switch hold {
    case .limitBlocked: (0, .usageLimit)
    case .contextExhausted: (1, .contextFull)
    case .writesPaused(.providerWritesOff(let provider)):
      (2, .other("messages to \(provider.displayName) sessions wait until you turn on Type into \(provider.displayName) sessions"))
    // Below a running turn: on every first turn its own records are about to end this wait. Past that turn it says so.
    case .writesPaused(.selfCheckWaiting): (13, .automationPaused)
    case .writesPaused: (2, .automationPaused)
    case .rotationHold, .inputLocked: (3, .rotationInProgress)
    // It stands until the owner types, whatever a turn does, so it comes before what one turn end clears.
    case .planModeNotCarried: (3, .planModeNotCarried)
    case .turnFailed: (4, .lastTurnFailed)
    case .sessionEnded: (5, .notRunning)
    case .firstTurnPending: (6, .waitingForFirstTurn)
    case .breakerOpen: (7, .inputUnconfirmed)
    case .userTyping, .userDraft: (8, .userTyping)
    case .unseenEnter: (8, .other(MessagingText.unseenEnterHold))
    case .ownWriteInBox(.handoffRequest):
      (8, .other("Corc's handoff request is in the recipient's input box. Clear it to allow automatic delivery when the session is ready."))
    case .ownWriteInBox: (8, .other(hold.text))
    case .permissionPrompt: (9, .other("a permission prompt shows"))
    case .elicitationDialog: (9, .other("a dialog shows"))
    case .codexSubAgentShown: (9, .other("Codex shows a sub-agent's conversation"))
    case .codexHooksReview: (9, .other("Codex asks you to review its hooks"))
    case .codexSubAgentRunning: (9, .other("a Codex sub-agent is running"))
    case .codexSubAgentUnclear: (9, .other("Corc can't tell whether this session's Codex sub-agent ended. Deliver Now sends one anyway"))
    case .codexSubAgentChecking: (9, .other("Corc is checking this session's log for a running Codex sub-agent"))
    case .claudeTeammateViewShown: (9, .other("Claude shows a teammate's conversation"))
    case .claudeScreenUnclear: (9, .other("Corc can't tell which Claude conversation shows"))
    case .claudeNotFullScreen: (9, .other("Claude isn't showing its full-screen view"))
    // The raw screen hold, including a missing box after a minute, still blocks every write. Use the side-conversation reason
    // when a settled footer and input box identify `/side` (CT-141); draft text proves nothing.
    case .codexScreenUnclear(let doubt)
      where [.statusLineCut, .inputBoxHidden, .inputBoxNotFound].contains(doubt) && CodexScreenReader.hasAnchoredSideFooterForMessage(screen):
      (9, .other("Codex shows a sub-agent's conversation"))
    case .codexScreenUnclear(.inputBoxNotFound): (9, .other(hold.text))
    case .codexScreenUnclear(let doubt): (9, .other("Corc can't tell which Codex conversation shows: \(doubt.text)"))
    case .arbiterBusy(let reason): (10, .other(reason))
    // The owner scrolled the pane up (CT-176): a recentOutput hold in its own words, at its rank.
    case .leadScrolledUp: (12, .leadScrolledUp)
    // A handoff request never waits in the message loop; its words are the rotation's (`RotationObservationMaker`).
    case .leadScrolledUpForHandoff: (12, .other(hold.text))
    // A limit's own "continue" alone holds on these: a message never asks for that verdict (CX5).
    case .noUsageLimit, .limitScreenNotCaptured, .limitGoalPausedByOwner, .limitScreenChanged, .limitBoxHasText: (12, .other(hold.text))
    case .pasteModeOff: (11, .other("the session isn't ready for pasted text"))
    case .unrecognizedSignal: (11, .other("waiting for the next turn end"))
    // A teammate's report is due: the turn it starts is the agent working (cl5a).
    case .agentWorking, .turnInterrupted, .compacting, .compactionUnconfirmed, .sessionRestarted, .recentOutput,
      .turnSettling, .teammateReportDue:
      (12, .agentWorking)
    }
  }
}

extension MessagingProvider {
  public init(_ provider: Provider) {
    switch provider {
    case .claude: self = .claude
    case .codex: self = .codex
    }
  }
}
