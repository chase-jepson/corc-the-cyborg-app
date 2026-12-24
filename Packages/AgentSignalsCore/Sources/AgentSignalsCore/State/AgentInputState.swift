import Foundation
import SessionAllocation

/// Where one agent's input stands (§3.4). Only `atPrompt` can take an automatic write, and only when
/// every other rule of `injectionVerdict` holds too.
public enum AgentInputState: Sendable, Equatable {
  /// No session start and no turn end seen yet.
  case starting
  /// A turn, a tool or a compaction is running.
  case working
  /// A permission prompt or an MCP elicitation dialog shows.
  case awaitingPermission
  /// The last lifecycle signal is a clean turn end or a fresh session start.
  case atPrompt(since: Date)
  /// At the prompt, but the user typed since the last prompt went in: there may be a draft.
  case userDrafting(since: Date)
  /// The last turn ended on a usage limit (A1). Claude's limit dialog can put a paid option under Enter.
  case limitBlocked(UsageLimitHit)
  /// The context is full (fold B): any input would fail again.
  case contextExhausted(ContextExhaustion)
  /// The last turn ended on another error, or one Corc cannot classify (I31).
  case turnFailed(error: String)
  case exited
  /// A lifecycle signal Corc could not read or does not know, or a compaction with no turn end
  /// after it.
  case unknown(String)
}

/// A failed turn that blocks every automatic write (A1, §3.4 failed-turn table). Later reports of the
/// same failure fold in: a usage limit gains its window and reset time; a specific kind (limit, full
/// context) is never downgraded to `other` by a vaguer report of the same failure.
public struct TurnBlock: Sendable, Equatable {
  public let error: String
  public let kind: TurnFailure.Kind
  public let since: Date

  public init(error: String, kind: TurnFailure.Kind, since: Date) {
    self.error = error
    self.kind = kind
    self.since = since
  }

  func combining(_ failure: TurnFailure) -> TurnBlock {
    switch (kind, failure.kind) {
    case (.usageLimit(let old), .usageLimit(let new)):
      return TurnBlock(error: error, kind: .usageLimit(old.filling(from: new)), since: since)
    case (.usageLimit, .other), (.contextExhausted, .other):
      return self
    default:
      return TurnBlock(error: failure.error, kind: failure.kind, since: since)
    }
  }

  var state: AgentInputState {
    switch kind {
    case .usageLimit(let hit): .limitBlocked(hit)
    case .contextExhausted(let exhaustion): .contextExhausted(exhaustion)
    case .other: .turnFailed(error: error)
    }
  }

  var hold: InjectionHold {
    switch kind {
    case .usageLimit(let hit): .limitBlocked(hit)
    case .contextExhausted(let exhaustion): .contextExhausted(exhaustion)
    case .other: .turnFailed(error: error)
    }
  }
}

/// The kind of automatic write asking for a verdict.
public enum WriteKind: Sendable, Equatable, CaseIterable {
  /// A message from another agent, delivered at the recipient's pause.
  case message
  /// Chase's Deliver Now: overrides only the typing rule, an open breaker (F2 #3), a sub-agent Corc can't tell has ended, and a fresh session's wait after Plan mode.
  case deliverNow
  /// The rotation's handoff request: the one write a rotation hold lets through.
  case handoffRequest
  /// "Continue with the next step" after a rotation. It holds at a limit, as every other kind does (A3).
  case continuePrompt
  /// The one typed "continue" after a Codex limit resets (CX5, A1's one exception, A3): only with a
  /// `LimitContinueClearance`, on a captured limit screen. Everything else about it holds as for any write.
  case limitContinue
}

/// What a limit's one write types, by the captured screen it stands on (CX5; Chase, 2026-11-02: "Yes, resume it"). A typed line leaves a goal paused, so a goal's limit takes the goal's own
/// command, and a plain limit takes the line. Neither goes on the other's screen.
public enum LimitResume: Sendable, Equatable {
  case continueLine
  case goalResume

  /// What Corc's words call it: "Corc types “continue” …", "Corc types “/goal resume” …".
  public var typedWords: String {
    switch self {
    case .continueLine: "continue"
    case .goalResume: PromptLine.goalResume.text
    }
  }

  /// The line it types: the one line, its nonce the marker its echo and record are found by (§3.5, I26), or the goal's command. Nil when the nonce makes no line.
  func line(nonce: String) -> PromptLine? {
    switch self {
    case .continueLine:
      try? PromptLine.request("Corc resume \(nonce): your usage limit has reset. Continue with the task you were working on.", marker: nonce).get()
    case .goalResume: .goalResume
    }
  }
}

/// What lets a `WriteKind.limitContinue` past a usage limit's hold (CX5, A1's one exception). Only the limit watch makes
/// one, and only with `codexWritesEnabled` and `codexLimitContinue` on; the verdict takes it only with
/// `SignalSupport.isCodexLimitContinueEnabled` on at that drain.
public struct LimitContinueClearance: Sendable, Equatable {
  /// When the "continue" comes due: the reset plus its jitter (`PendingResume.continueDue`).
  public let due: Date
  /// What it types. The write's bytes come from here (`AutomationWrite.limitContinue`), and the verdict holds it to what the screen shows, so the two can't disagree.
  public let resume: LimitResume
  /// #86 I8: the limit this write is for, when the pane was relaunched during its wait — the CLI's own report, as the limit watch saved it. A relaunched
  /// pane's monitor reads its CLI's records from its own launch on, so its machine never holds that limit. Nil for a pane that shows its limit itself.
  public let relaunchedLimit: UsageLimitHit?

  public init(due: Date, resume: LimitResume, relaunchedLimit: UsageLimitHit? = nil) {
    self.due = due
    self.resume = resume
    self.relaunchedLimit = relaunchedLimit
  }
}

/// Which write of a `PromptInjection` the verdict is for.
public enum VerdictCheckpoint: Sendable, Equatable {
  /// Before write 1a (the line paste): the output must have been quiet for a second.
  case beforePaste
  /// Before write 1b (the body paste): the line's own echo is expected, so the quiet rule is skipped.
  case beforeBody
  /// Before write 2 (the CR): the pastes' own echo is expected, so the quiet rule is skipped.
  case beforeEnter
}

/// What the agent's arbiter says about this write (A16).
public enum ArbiterGrant: Sendable, Equatable {
  case granted
  case busy(String)
}

/// The facts outside the signal stream that a verdict needs.
public struct VerdictContext: Sendable, Equatable {
  public let writeGate: WriteGate
  public let terminal: TerminalModeTracker
  public let isRotationHold: Bool
  public let isInputLocked: Bool
  public let arbiter: ArbiterGrant
  /// A pane's input box, looked at right before the drain (lane-rsafe); for a check after a write's
  /// first byte, the look right before that byte (`PaneInjectionRunner`). Nil: no look. A Codex pane's reads empty
  /// only on a positive read of its idle main box (`ClaudeBoxLook(codexOn:)`, CX7).
  public let claudeBox: ClaudeBoxLook?
  /// Which conversation a Claude pane's screen shows (`ClaudeViewReader`, cl5a), read with the same screen as
  /// `claudeBox` — a pane with no view reads `main`. Nil: no reading was made (a Codex pane's is never read).
  public let claudeView: ClaudeViewReading?
  /// Which conversation a Codex pane's screen shows, read right after the drain (CT-122). A Codex pane
  /// with no reading holds; a Claude pane's is never read.
  public let codexScreen: CodexScreenReading?
  /// A Claude pane's lead region, read with the same screen as `claudeView` (`ClaudeLeadRegion.reading(on:of:)`, cl5b):
  /// rule 4's region rule. Nil: none to read (no view, a version whose layout is unproven, a Codex pane) — the byte
  /// rule alone.
  public let leadRegion: LeadRegionReading?
  /// This write's way past a usage limit's hold (CX5); nil for every other write, and with the switch off.
  public let limitContinue: LimitContinueClearance?
  /// What the same screen as `codexScreen` says of a limit, read only for a write that has a clearance.
  public let codexLimitScreen: CodexLimitScreenReading?
  /// The owner's Rotate Anyway passed a Codex sub-agent Corc can't tell has ended (CX8): this rotation's handoff request may go.
  /// No other write, and never over a sub-agent known to run.
  public let isSubAgentDoubtPassed: Bool
  /// This fresh session lost Plan mode, and it waits for the owner (`PaneAutomationHolds`, CX8).
  public let isPlanModeWait: Bool

  public init(
    writeGate: WriteGate, terminal: TerminalModeTracker, isRotationHold: Bool = false, isInputLocked: Bool = false,
    arbiter: ArbiterGrant = .granted, claudeBox: ClaudeBoxLook? = nil, claudeView: ClaudeViewReading? = nil,
    leadRegion: LeadRegionReading? = nil, codexScreen: CodexScreenReading? = nil,
    limitContinue: LimitContinueClearance? = nil, codexLimitScreen: CodexLimitScreenReading? = nil,
    isSubAgentDoubtPassed: Bool = false, isPlanModeWait: Bool = false
  ) {
    self.writeGate = writeGate
    self.terminal = terminal
    self.isRotationHold = isRotationHold
    self.isInputLocked = isInputLocked
    self.arbiter = arbiter
    self.claudeBox = claudeBox
    self.claudeView = claudeView
    self.codexScreen = codexScreen
    self.leadRegion = leadRegion
    self.limitContinue = limitContinue
    self.codexLimitScreen = codexLimitScreen
    self.isSubAgentDoubtPassed = isSubAgentDoubtPassed
    self.isPlanModeWait = isPlanModeWait
  }

  /// The same facts, with `look` as the Claude input box's look. The screen's reading of which conversation shows
  /// stays: each check after the first byte reads the screen of its own drain. So does the lead region.
  public func seeing(_ look: ClaudeBoxLook?) -> VerdictContext {
    VerdictContext(
      writeGate: writeGate, terminal: terminal, isRotationHold: isRotationHold, isInputLocked: isInputLocked,
      arbiter: arbiter, claudeBox: look, claudeView: claudeView, leadRegion: leadRegion, codexScreen: codexScreen,
      limitContinue: limitContinue, codexLimitScreen: codexLimitScreen, isSubAgentDoubtPassed: isSubAgentDoubtPassed,
      isPlanModeWait: isPlanModeWait)
  }
}

/// Allowed only with no holds. Every hold carries plain words for the pane's banner.
public struct InjectionVerdict: Sendable, Equatable {
  public let holds: [InjectionHold]

  public var isAllowed: Bool { holds.isEmpty }
  public var reason: String { holds.first?.text ?? "Ready for input." }
}

public enum InjectionHold: Sendable, Equatable {
  case writesPaused(WritePause)
  case firstTurnPending
  case agentWorking
  case turnInterrupted
  case compacting
  case compactionUnconfirmed
  /// A `SessionStart` that is not fresh (`clear`, a `resume` after turns): §3.4 rule 2.
  case sessionRestarted
  case permissionPrompt
  case elicitationDialog
  case unrecognizedSignal(String)
  case sessionEnded
  case recentOutput
  /// Rule 4's hold, when the newest look shows a Claude lead scrolled up (CT-176, owner words): the same hold as
  /// `recentOutput` for every decision, with words that tell the owner what to do.
  case leadScrolledUp
  /// The same, for the rotation's handoff request (CT-176, owner words): it names the hand-off, not messages.
  case leadScrolledUpForHandoff
  /// A Codex turn ended a moment ago: Codex may start its next turn on its own (C0b2 R5).
  case turnSettling
  case pasteModeOff
  case userTyping
  case userDraft
  /// The owner's Enter went in with no prompt record, nothing typed after it (lane-cx3 S3): a `/` command
  /// such as Codex's `/compact`, or an Enter that took a completion. It holds like a draft. (Codex's `/goal`
  /// writes a `user.goal` item, which takes its Enter: `AgentSignal.Kind.goalCommand`.)
  case unseenEnter
  case limitBlocked(UsageLimitHit)
  /// A limit's own "continue" with no usage limit standing: it has nothing to continue from (CX5, I2).
  case noUsageLimit
  /// A limit's "continue" that is due, on a screen that is no captured limit screen (CX5, D4, I3): the screen Corc can't recognize, so it can't tell what typing would do.
  case limitScreenNotCaptured
  /// A limit's write that is due, on a captured limit screen that asks for the other one: the screen changed since Corc chose what to type (CX5).
  case limitScreenChanged
  /// The same on a captured limit screen whose input box holds text: a paste would join it.
  case limitBoxHasText
  case contextExhausted(ContextExhaustion)
  case turnFailed(error: String)
  case rotationHold
  case inputLocked
  /// A fresh session that lost Plan mode waits for the owner (CX8): a typed write would start a turn in default mode, and that turn could edit files. The owner's own key ends the wait.
  case planModeNotCarried
  /// Corc's own write stands in the box, with no Enter (CX8g): only the owner's Enter or erasing it ends this, and nothing goes on top of it.
  case ownWriteInBox(WriteKind)
  case breakerOpen(String)
  case arbiterBusy(String)
  /// Claude shows a teammate's or sub-agent's conversation: typed input would go there (cl5a, PQ-3; provisional
  /// words).
  case claudeTeammateViewShown
  /// Corc can't tell which Claude conversation shows (cl5a, PQ-3): it fails closed before the first byte.
  case claudeScreenUnclear
  /// Claude isn't on its full-screen view while the session has an agent (review-cl5d MUST-1; provisional words).
  case claudeNotFullScreen
  /// A Claude teammate went idle, stopped or messaged the lead: Claude starts a lead turn for it with no hook, any
  /// moment now (cl5a; provisional words).
  case teammateReportDue
  /// Codex shows a sub-agent's conversation: typed input would go there (CT-122, provisional words).
  case codexSubAgentShown
  /// Corc can't tell which Codex conversation shows (CT-122): it fails closed.
  case codexScreenUnclear(CodexScreenDoubt)
  /// Codex shows "Hooks need review" at its launch: a typed Enter picks Review hooks (CX4, provisional words).
  case codexHooksReview
  /// A Codex goal the owner paused: the limit's continue types nothing (N10).
  case limitGoalPausedByOwner
  /// A Codex sub-agent runs: its approval could land as Corc presses Enter (M3, provisional words).
  case codexSubAgentRunning
  /// A sub-agent's own rollout can't say whether it ended, or the history can't be read (M3, provisional words). Deliver Now alone passes it.
  case codexSubAgentUnclear
  /// Corc is still reading this session's earlier records for a sub-agent (M3, provisional words).
  case codexSubAgentChecking

  public var text: String {
    switch self {
    case .writesPaused(let pause): pause.text
    case .firstTurnPending: "Waiting for this session's first turn."
    case .agentWorking: "The agent is working."
    case .turnInterrupted: "The last turn did not end — it may have been interrupted. Waiting for the next turn end."
    case .compacting: "The session is compacting."
    case .compactionUnconfirmed: "Compaction finished. Waiting for the next turn end."
    case .sessionRestarted: "The session restarted. Waiting for the next turn end."
    case .permissionPrompt: "A permission prompt shows in this session."
    case .elicitationDialog: "A dialog shows in this session."
    case .unrecognizedSignal(let reason): "\(reason) Waiting for the next turn end."
    case .sessionEnded: "The session has ended."
    case .recentOutput: "The session is still printing."
    case .leadScrolledUp: "This session was scrolled up, so its messages wait for its next turn."
    case .leadScrolledUpForHandoff: "This session was scrolled up, so its handoff waits for its next turn."
    case .turnSettling: "The agent just finished a turn. Corc waits a moment in case it starts the next one on its own."
    case .pasteModeOff: "The session is not ready for pasted text."
    case .userTyping: "You typed in this session. Corc waits for your next turn to end."
    case .userDraft: "You typed in this session during the last turn. Corc waits until you send it."
    case .unseenEnter:
      "You pressed Enter, and Corc couldn't see a prompt go in — a / command, or a completion? Corc waits for your next prompt."
    case .limitBlocked(let hit):
      "Usage limit: \(hit.subscription.provider.signalName) hit its \(hit.window.label) limit. Corc types nothing here."
    case .noUsageLimit: "This session isn't at a usage limit."
    case .limitScreenNotCaptured: "Corc can't recognize this session's screen."
    case .limitScreenChanged: "This session's screen changed since Corc looked, so Corc looks again."
    case .limitBoxHasText: "This session's input box has text in it."
    case .contextExhausted: "Context full: any input would fail again. Corc types nothing here."
    case .turnFailed: "The last turn ended with an error — type in the pane to retry."
    case .rotationHold: "A rotation is in progress."
    case .inputLocked: "Input is locked during the rotation."
    case .planModeNotCarried: "Plan mode didn't carry over, so Corc holds its messages until you type in this session. Deliver Now sends one anyway."
    // Not "press Enter": the run that asked is gone, and Enter would spend a turn nobody captures (CX8h).
    case .ownWriteInBox(.handoffRequest): "Corc's handoff request is in this session's box. Erase it, and the rotation goes on."
    // Not "erase it": one ctrl-U takes a line in Codex and a row in Claude, and what's left goes out with the next prompt (CX8j, live: 8 presses at 38 columns). The request above erases in one.
    case .ownWriteInBox: "Corc's message is in this session's box. Press Enter to send it, or clear the box."
    case .breakerOpen(let reason): "Corc couldn't confirm its last input — check this session. (\(reason))"
    case .arbiterBusy(let reason): reason
    case .teammateReportDue: "A teammate's report is coming. Corc waits until the turn it starts ends."
    case .claudeTeammateViewShown:
      "Claude is showing a teammate's conversation, so Corc holds its messages until you go back to the main one."
    case .claudeScreenUnclear: "Corc can't tell which Claude conversation shows."
    case .claudeNotFullScreen: "Claude isn't showing its full-screen view, so Corc can't see where typed text would go."
    case .codexHooksReview: "Codex is asking you to review its hooks, so Corc holds its messages until you answer."
    case .limitGoalPausedByOwner: "You paused this session's goal, so Corc types nothing here."
    case .codexSubAgentRunning: "A Codex sub-agent is running, so Corc holds its messages until it ends."
    case .codexSubAgentUnclear:
      "Corc can't tell whether a Codex sub-agent in this session ended, so it holds its messages. Deliver Now sends one anyway."
    case .codexSubAgentChecking: "Corc is checking this session's log for a running Codex sub-agent."
    case .codexSubAgentShown:
      "Codex is showing a sub-agent's conversation, so Corc holds its messages until you go back to the main one."
    case .codexScreenUnclear(.inputBoxNotFound): "Corc can't find Codex's input box on its screen."
    case .codexScreenUnclear(let doubt):
      "Corc can't tell which Codex conversation is on screen: \(doubt.text). It holds its messages until it can."
    }
  }
}

/// Whether a turn may still start in a pane, or runs now (C0b2 R5): what a write's first byte and a
/// retire's signal wait for (`AgentInputStateMachine.turnSettle(now:)`).
public enum TurnSettle: Sendable, Equatable {
  /// No turn runs, and none is expected to start on its own.
  case settled
  /// A Codex turn ended this many seconds too recently: a goal may start the next one on its own.
  case settling(TimeInterval)
  /// A turn runs: its work, a dialog it waits at, or its compaction.
  case turnRunning
  /// A Claude turn Claude started on its own runs: a background task finished (V1h V2).
  case backgroundTaskTurnRunning
  /// The pane's own main chain did or learned something after a rotation's handoff was taken (`HandoffMark`;
  /// review-rot4): a turn that started with no prompt — a teammate's idle notice starts one — and may have
  /// ended again, a tool line, a `Stop`. That handoff no longer says where the work is.
  case activitySinceHandoff
}

/// When a rotation's handoff was taken: what the pane's own main chain does after that makes the handoff stale
/// (`AgentPaneSignals.turnSettle(now:since:)`).
public enum HandoffMark: Sendable, Equatable {
  /// The agent wrote it: the reply of the turn that answered the request holds this nonce. That turn's end
  /// is the mark.
  case reply(nonce: String)
  /// Corc built it from the transcript, at this time.
  case built(at: Date)
}

/// One prompt submission as the machine applied it: Claude `UserPromptSubmit`, a Codex rollout user
/// message. `userEnterAt` is the user's own typed Enter it consumed (`DraftTracker`, first in first
/// out); nil when it consumed none — a queued or scheduled prompt, or Corc's own CR, which never
/// passes the keystroke tap. A turn Claude starts on its own for a background task is no submission at
/// all (`AgentSignal.Kind.automaticPrompt`).
public struct PromptSubmission: Sendable, Equatable {
  public let at: Date
  public let userEnterAt: Date?

  public init(at: Date, userEnterAt: Date?) {
    self.at = at
    self.userEnterAt = userEnterAt
  }
}
