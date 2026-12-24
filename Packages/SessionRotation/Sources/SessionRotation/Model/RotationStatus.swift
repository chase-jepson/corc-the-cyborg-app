import enum AgentSignalsCore.CodexSubAgentDoubt
import enum AgentSignalsCore.InjectionHold
import struct AgentSignalsCore.SessionDependents
import AgentStateCore
import Foundation

/// Why a rotation that is due does not start now. The pane banner names it (plan §4).
public enum RotationWait: Sendable, Equatable {
  /// The minimum notice runs until then (PF14).
  case notice(until: Date)
  /// Not Now (or Cancel) holds until the forced threshold.
  case heldByOwner
  /// Rotation is "Ask first": waiting for Rotate Now.
  case askFirst
  /// Rotation is Off, or "Don't Rotate This Session". A full context offers Start Fresh Session.
  case rotationOff
  /// The successor started at or above the pending threshold (I16).
  case largeHandoff
  /// The hourly cap on automatic rotations is reached (I16).
  case hourlyLimit
  /// Failed rotations in a row paused automatic rotation until Try Again.
  case pausedAfterFailures
  /// "You typed in this session — rotation stopped": automatic rotation waits for Try Again.
  case stoppedByYourInput
  /// A Codex goal rolled back two runs in a row: every rotation waits for Try Again (C0b2 R5).
  case goalKeepsWorking
  /// The same hold when the latest of those rollbacks was a turn Claude started on its own: for a finished
  /// background task (V1h V2; a Monitor starts one for every event), or a scheduled one — a cron or `/loop`
  /// fire, an auto-continuation (V1j, review-cl3b SHOULD-2).
  case backgroundTasksKeepWorking
  /// The same hold when the latest of those rollbacks was the session's own work after its handoff
  /// (`keptWorkingAfterHandoff`): the handoff went stale twice in a row (Chase's Q121, 2026-10-12).
  case keptWorkingAfterHandoff
  /// The same hold when the latest of those rollbacks was for background processes that started during the
  /// handoff and that no banner had named (`backgroundProcessesStarted`): the run went back to the safe point
  /// by itself, and the second such rollback in a row holds until Try Again (lane-proc R1). Before, this kind
  /// counted toward nothing: a process that started in every handoff turn and ended again sent Chase's own
  /// rotation round for good, a handoff turn and a fresh session each time.
  case processesKeepStarting([ProtectedOperation])
  /// The same hold when the latest of those rollbacks was for the CLI's own hook, or another of its helpers, that still ran when the run's wait for it ended
  /// (`cliHelpersStillRunning`, lane-mark4 item 1): it went back for one twice in a row.
  case cliHelpersKeepRunning([ProtectedOperation])
  /// The same hold when the latest of those rollbacks was for teammates, sub-agents or scheduled tasks that
  /// started during the handoff (`dependentsStarted`).
  case dependentsKeepStarting(SessionDependents)
  /// The session still has teammates, background sub-agents or scheduled tasks, and a rotation ends them with
  /// its process (review-install S1): every rotation waits for Rotate Anyway — the owner's own too, once.
  case subAgentsRunning(SessionDependents)
  /// No positive at-prompt verdict; the reason comes from the input state.
  case notAtPrompt(String)
  /// The same with no turn running: the agent has paused, so these words say what the rotation waits for (CX8g).
  case idleHold(String)
  /// Background processes or the git index lock (Rotate Anyway names them).
  case backgroundProcesses([ProtectedOperation])
  /// The CLI's own hook, or another of its helpers, that a run went back for (`cliHelpersStillRunning`, lane-mark4 item 1), or that it started between turns (lane-mark11 item 3),
  /// still runs. Corc ends none by its own choice: the rotation goes once it has ended. Rotate Anyway passes it, and retire may end it then. What left the CLI's tree from one of
  /// its own is never here: no rotation waits for it, and retire never ends it (lane-mark12 item 2).
  case cliHelpersRunning([ProtectedOperation])
  /// A Codex session that has not finished a turn yet.
  case firstTurn
  /// The CLI process is gone.
  case sessionEnded
  /// Another automation step holds this agent (A16).
  case otherAutomation(ArbiterRefusal)

  public var description: String {
    switch self {
    case .notice: "Waiting for the minimum notice."
    case .heldByOwner: "Rotation held."
    case .askFirst: "Waiting for Rotate Now."
    case .rotationOff: "Rotation is off for this session."
    case .largeHandoff: "The handoff is large; rotation is held."
    // A try that rolled back counts too, so the words never say it rotated (lane-mark6 item 8a).
    case .hourlyLimit: "This session tried to rotate too often in the last hour; rotation is held."
    case .pausedAfterFailures: "Rotation failed twice in a row; it waits for Try Again."
    case .stoppedByYourInput: "You typed in this session — rotation stopped."
    case .goalKeepsWorking: "Codex keeps working on a goal, so rotation is paused. Click Try Again when the goal is done."
    case .backgroundTasksKeepWorking:
      "Claude keeps starting turns on its own (scheduled or background tasks), so rotation is paused. Click Try Again when they finish."
    case .keptWorkingAfterHandoff: "\(RotationRollback.keptWorkingText) Rotation is paused — click Try Again when it is done."
    case .processesKeepStarting(let operations):
      "Background processes keep starting during the handoff (\(ProtectedOperation.shown(operations).map(\.name).joined(separator: ", "))), so rotation is paused. Click Try Again when they are done."
    case .cliHelpersKeepRunning(let helpers):
      "Your CLI kept running \(Self.cliHelperNames(helpers)) past Corc's wait, so rotation is paused. Click Try Again when \(Self.isOneProcess(helpers) ? "it ends" : "they end")."
    case .dependentsKeepStarting(let dependents) where dependents.isOnlyUnclear:
      "Corc can't tell whether a sub-agent of this session ended, so rotation is paused. Click Try Again when it has."
    case .dependentsKeepStarting(let dependents):
      "New work keeps starting during the handoff (\(dependents.listText)), so rotation is paused. Click Try Again when it is done."
    case .subAgentsRunning(let dependents) where dependents.isOnlyUnclear:
      "Corc can't tell whether a sub-agent of this session ended — rotating would end it."
    case .subAgentsRunning(let dependents):
      "\(dependents.listText) still \(dependents.isPlural ? "run" : "runs") — rotating ends \(dependents.isPlural ? "them" : "it")."
    case .notAtPrompt(let reason): "Rotating when the agent pauses (\(reason))."
    case .idleHold(let words): words
    case .backgroundProcesses(let operations):
      ProtectedOperation.shown(operations).count == 1
        ? "Waiting for 1 background process." : "Waiting for \(ProtectedOperation.shown(operations).count) background processes."
    case .cliHelpersRunning(let helpers): Self.cliHelpersRunningWords(helpers)
    case .firstTurn: "This Codex session hasn't finished a turn since Corc started it."
    case .sessionEnded: "This session has ended."
    case .otherAutomation(let refusal): refusal.description
    }
  }

  /// "node", or "node, claude": what the CLI started for itself, never the agent's work (lane-mark4 item 1). Most are a hook that runs when a turn ends, but a status-line run, a server
  /// or a notify program reads the same, so the words never say which (lane-mark6 item 3).
  /// lane-mark15 (headed-mark6 R5 data: "git, Python, Python, git, git-remote-http, git"): `git` and its helpers read as one "git". lane-mark16 item 5 (review-mark6 R9 F5): each
  /// name once, where it first stands, with how many processes it stands for when more than one: "git (3), Python (2)". So "it" or "they" after the words follows the number of
  /// processes they name (`isOneProcess`), never the number of names: "git (2)" for git and git-remote-https, "they end".
  static func cliHelperNames(_ helpers: [ProtectedOperation]) -> String {
    var order: [String] = []
    var counts: [String: Int] = [:]
    for helper in distinctProcesses(helpers) {
      let name = helper.isGit ? "git" : helper.name
      if counts[name] == nil { order.append(name) }
      counts[name, default: 0] += 1
    }
    return order.map { name in counts[name, default: 0] > 1 ? "\(name) (\(counts[name, default: 0]))" : name }.joined(separator: ", ")
  }

  /// Each process in `helpers` once, by its identity, in order: a list that names one twice still names one process.
  static func distinctProcesses(_ helpers: [ProtectedOperation]) -> [ProtectedOperation] {
    var seen: Set<ProtectedOperation.Identity> = []
    return helpers.filter { seen.insert($0.identity).inserted }
  }

  /// Whether the words for `helpers` name one process: "it", else "they".
  static func isOneProcess(_ helpers: [ProtectedOperation]) -> Bool {
    distinctProcesses(helpers).count == 1
  }

  /// The hold's words for `helpers` (lane-mark4 item 1): Rotate Anyway passes them, the rotation goes on, and retire ends what still runs with the old session (headed-mark5's
  /// words FIX: "Rotate Anyway ends it." said the click ends it). Never git (lane-mark14 L1): with a `git` among them the click waits for it, and a hold of git alone offers no
  /// click (`hasRotateAnyway`).
  static func cliHelpersRunningWords(_ helpers: [ProtectedOperation]) -> String {
    let isOne = isOneProcess(helpers)
    let lead = "Your CLI is still running \(cliHelperNames(helpers)). Corc rotates once \(isOne ? "it ends" : "they end")."
    let others = helpers.filter { !$0.isGit }
    guard !others.isEmpty else { return lead }
    guard others.count == helpers.count else { return lead + " Rotate Anyway goes on once git ends and ends \(cliHelperNames(others)) with this session." }
    return lead + " Rotate Anyway goes on now and ends \(isOne ? "it" : "them") with this session."
  }

  /// Whether a hold on `operations` offers Rotate Anyway: it passes only what is no `git` (lane-mark14 L1), so a hold of git alone offers none.
  public static func hasRotateAnyway(_ operations: [ProtectedOperation]) -> Bool {
    // Read as the banner reads them (`ProtectedOperation.shown`): a shell whose only child is git gives way to it, so a Bash job that runs git alone is a hold of git alone.
    ProtectedOperation.shown(operations).contains { $0.kind == .process && !$0.isGit }
  }
}

/// Why a rotation stopped before a won cutover. The predecessor keeps its cell, conversation and
/// messages in every case (I5).
public enum RotationRollback: Sendable, Equatable {
  /// A9: the predecessor got input or started a turn after the handoff request.
  case youTyped
  /// The predecessor still held text Chase typed and never sent when its input locked (review-f3 round 3
  /// N1, CT-76): retiring it would lose that text.
  case unsentDraft
  /// The predecessor's last input was an Enter whose prompt Corc never saw go in — a `/` command, or
  /// a completion — with nothing typed after it (lane-cx3 S3). It may have left text, so it holds as
  /// `unsentDraft` does, in its own words.
  case unseenEnter
  /// Background processes the banner never named started after the safe point — in the handoff turn,
  /// say — and retire would stop them (review-f3 B3): back to the safe point, whose banner names them.
  /// Not shown and not a failure.
  case backgroundProcessesStarted([ProtectedOperation])
  /// The CLI's own hook, or another of its helpers, still ran when the run's wait for it ended (`RotationCoordinator.helperWaitLimit`, lane-mark4 item 1): retire would end it with
  /// the old session, and Corc ends none by its own choice. Back to the safe point, whose banner names it as the CLI's (`RotationWait.cliHelpersRunning`), and the rotation goes once
  /// it has ended. Not shown and not a failure; counted with the rollbacks the run retries by itself.
  case cliHelpersStillRunning([ProtectedOperation])
  /// The look at the predecessor's processes right before the cutover didn't answer in time: nothing is
  /// stopped unread (review-f3a L6).
  case processesUnreadable
  case cancelled
  /// No handoff within 10 minutes.
  case noHandoff
  /// The final reply had no handoff with this rotation's nonce.
  case handoffNotReceived
  /// The injector could not confirm the handoff request (breaker open).
  case inputNotConfirmed
  /// The verdict changed under the write lock and nothing was typed: back to waiting for a safe
  /// point. Not shown and not a failure.
  case heldAtWrite(String)
  /// A9 for a turn no one typed: Codex started another turn in the predecessor on its own (an active
  /// goal, C0b2 R5), or one runs at the last look before the cutover. The handoff no longer says where
  /// the work is: back to waiting for a safe point. Not shown and not a failure.
  case turnStartedOnItsOwn
  /// A9 for a turn no one typed, in a Claude predecessor: Claude started a turn on its own — for a background
  /// task that finished (V1h V2), or a scheduled one: a cron or `/loop` fire, an auto-continuation, whose line
  /// looked typed until its record came (V1j, review-cl3b SHOULD-2) — during the run or at a look before the
  /// cutover. As `turnStartedOnItsOwn`: back to waiting for a safe point, not shown and not a failure, and
  /// counted with the goal's toward the own-turn hold (CT-117).
  case backgroundTaskTurn
  /// A Claude predecessor kept working after it wrote its handoff (or after Corc began to build one): the
  /// same prompt went on (`TurnEnd.wentOnAfterItsReply` — a teammate's message it answered, a Stop hook), or its
  /// main chain did anything since (`TurnSettle.activitySinceHandoff`). That handoff is stale. As
  /// `backgroundTaskTurn` — back to the safe point, no failure, counted toward the own-turn hold — but in its own
  /// words, and shown at the safe point until the next run starts (Chase's Q121, 2026-10-12).
  case keptWorkingAfterHandoff
  /// A Claude predecessor's own turn runs at a look before the cutover (review-install MUST-1, review-rot4):
  /// under a Corc-built handoff, which asked it for nothing, or after a written handoff — a turn that
  /// started with no prompt for A9 to hear (a teammate's idle notice). Retiring it would end that turn's work
  /// mid-turn, and the handoff would no longer say where the work is. Back to waiting for a safe point, which
  /// is busy until that turn ends. Not shown and not a failure; counted with the own-turn rollbacks, so the
  /// second in a row holds until Try Again (each try may cost a handoff turn).
  case turnStillRunning
  /// The predecessor has a teammate, a background sub-agent or a scheduled task the owner never passed, at the
  /// last look before the cutover — one that started after the run began, in its handoff turn, say
  /// (review-install S1). Retiring it would end them: back to the banner that names them. Not shown and not a
  /// failure.
  case dependentsStarted(SessionDependents)
  /// The request was held at the write 3 times in a row: shown, and counted as a failure.
  case writeHeld(String)
  case handoffNotBuilt(String)
  case usageLimit
  /// The handoff request's own turn found the context full: Start Fresh Session is offered (PF17), on every
  /// setting (Q115).
  case contextFull
  /// The handoff request's turn ended with another error.
  case turnFailed
  /// The predecessor's CLI exited in its handoff turn: that session is gone (review-f3 B6).
  case predecessorEnded
  case handoffNotSaved(String)
  case successorDidNotStart(String)
  /// The owner turned Type into Codex sessions off during the run, before the cutover (CX8d, CX8e). A launch with it off doesn't use the profile that holds the folder's trust, so it could
  /// only fail in wrong words. No failure, no try against the hourly cap, and no Try Again. Nothing of the run stays: an owner's request is dropped, and with the toggle back the policy decides from a clean episode.
  case typingTurnedOff
  /// The same, between the handoff request's paste and its Enter. Corc types nothing more with the toggle off, so the request stays in the box, and only the owner can take it out.
  case typingTurnedOffRequestInBox
  /// No readiness nonce in the successor's first reply, or none within 5 minutes.
  case successorNotConfirmed
  /// The successor's first turn took in other input while it ran — a prompt, or a background task's
  /// notification, even one from a task that turn started (V1i N(b)): its reply may answer that input, so it
  /// confirms nothing, and that turn is over. Rolled back at once, not at the 5-minute deadline; a failed
  /// try, as `successorNotConfirmed` is.
  case successorTookInAnotherPrompt
  /// The successor's CLI exited before its first reply confirmed the handoff.
  case successorEnded
  /// A Codex successor never bound to its rollout (A23).
  case successorNotBound
  /// Another writer changed the journal first (I1).
  case lostCutover
  /// The successor's model name is one the journal refuses (a CLI would read it as a flag): it can
  /// never start, so no handoff is asked for.
  case invalidSuccessorIdentity(String)
  /// The journal refused a write; automation turns off for this agent.
  case journal(String)

  /// The pane banner's reason ("Rotation didn't finish: <reason>.").
  public var description: String {
    switch self {
    case .youTyped: "You typed in this session — rotation stopped."
    case .unsentDraft:
      "You have text typed in this session that isn't sent, so it keeps working. Send it, then click Try Again."
    case .unseenEnter:
      "You pressed Enter in this session, and Corc couldn't see a prompt go in — a / command, or a completion? So it keeps working. Send your next prompt, then click Try Again."
    case .backgroundProcessesStarted(let operations):
      "background processes started during the handoff: \(ProtectedOperation.shown(operations).map(\.name).joined(separator: ", "))"
    case .cliHelpersStillRunning(let helpers):
      "your CLI was still running \(RotationWait.cliHelperNames(helpers))"
    case .processesUnreadable: "Corc couldn't read this session's processes in time"
    case .cancelled: "you cancelled it"
    case .noHandoff: "no handoff in 10 min"
    case .handoffNotReceived: "the agent's reply had no handoff"
    case .inputNotConfirmed: "Corc couldn't confirm its input"
    case .heldAtWrite(let reason): reason
    case .turnStartedOnItsOwn: "Codex started another turn on its own, for an active goal"
    case .backgroundTaskTurn: "Claude started a turn on its own"
    case .keptWorkingAfterHandoff: "this session kept working after its handoff"
    case .turnStillRunning: InjectionHold.agentWorking.text
    case .dependentsStarted(let dependents) where dependents.isOnlyUnclear: "Corc can't tell whether a sub-agent of this session ended"
    case .dependentsStarted(let dependents): "\(dependents.listText) started during the handoff"
    case .writeHeld(let reason): "the agent never paused long enough for the handoff request (\(reason))"
    case .handoffNotBuilt(let detail): "Corc couldn't build a handoff" + Self.parenthetical(detail)
    case .usageLimit: "a usage limit hit"
    case .contextFull: "the context is full"
    case .turnFailed: "the last turn ended with an error"
    case .predecessorEnded: "this session ended during its handoff turn"
    case .handoffNotSaved(let detail): "the handoff couldn't be saved" + Self.parenthetical(detail)
    case .typingTurnedOff: "Type into Codex sessions went off in Settings ▸ Automation, so this rotation stopped."
    case .typingTurnedOffRequestInBox: "Type into Codex sessions went off in Settings ▸ Automation, so this rotation stopped. The handoff request is still in the box: erase it if you don't want it."
    case .successorDidNotStart(let detail): "the fresh session didn't start" + Self.parenthetical(detail)
    case .successorNotConfirmed: "the fresh session didn't confirm the handoff in 5 min"
    case .successorTookInAnotherPrompt:
      "the fresh session took in other input during its first turn, so Corc couldn't confirm it is ready"
    case .successorEnded: "the fresh session ended before it confirmed the handoff"
    case .successorNotBound: "the fresh session isn't bound to its conversation"
    case .lostCutover: "another change to this agent came first"
    case .invalidSuccessorIdentity(let detail): detail
    case .journal(let detail): detail
    }
  }

  /// The banner line for `keptWorkingAfterHandoff` (Chase's Q121, 2026-10-12); its `description` is the same words
  /// as a fragment, for the journal and the wait's parentheses.
  public static let keptWorkingText = "This session kept working after its handoff."

  /// " (detail)", its last period dropped to fit the sentence around it; "" with no detail (review-f3 B6:
  /// an error with no words of its own gets none, never its case name).
  static func parenthetical(_ detail: String) -> String {
    var text = detail.trimmingCharacters(in: .whitespacesAndNewlines)
    if text.hasSuffix(".") { text.removeLast() }
    return text.isEmpty ? "" : " (\(text))"
  }

  /// Counts toward "2 failed tries in a row" (plan §4). A cancel, Chase's own input or a held write is
  /// no failure.
  var countsAsFailure: Bool {
    switch self {
    case .cancelled, .youTyped, .unsentDraft, .unseenEnter, .heldAtWrite, .backgroundProcessesStarted, .cliHelpersStillRunning,
      .turnStartedOnItsOwn, .backgroundTaskTurn, .keptWorkingAfterHandoff, .turnStillRunning, .dependentsStarted, .typingTurnedOff, .typingTurnedOffRequestInBox:
      false
    default: true
    }
  }

  /// Chase's own input stopped it: automatic rotation waits for Try Again (A9).
  var isOwnersInput: Bool {
    self == .youTyped || isUnsentInput
  }

  /// The owner's toggle stopped it.
  public var isTypingStop: Bool {
    self == .typingTurnedOff || self == .typingTurnedOffRequestInBox
  }

  /// Something Chase left unsent stopped it: `unsentDraft` or `unseenEnter`.
  public var isUnsentInput: Bool {
    self == .unsentDraft || self == .unseenEnter
  }

  /// Shown on the pane after the rollback. `keptWorkingAfterHandoff` is, at the safe point it goes back to (Q121).
  var isShown: Bool {
    switch self {
    case .heldAtWrite, .backgroundProcessesStarted, .cliHelpersStillRunning, .turnStartedOnItsOwn, .backgroundTaskTurn, .turnStillRunning,
      .dependentsStarted:
      false
    default: true
    }
  }
}

/// What a running rotation waits for before its next step (lane-mark7 item 3): what the CLI started for itself that still runs, by name. Before, both waits showed "Writing a handoff…",
/// which the owner could read as Corc being stuck. The pane takes input all the while, and Cancel works.
public struct RotationRunWait: Sendable, Equatable {
  public enum Step: Sendable, Equatable {
    /// Before Corc types the handoff request: Claude's Stop hooks still run, and Claude would queue it (lane-mark6 item 7).
    case handoffRequest
    /// After the handoff turn, before the fresh session starts (lane-mark6 item 1).
    case launch
    /// Right before the switch, with the old pane's input locked (lane-mark15 L1c, headed-mark6 R2): the old pane's lock banner says what the run waits for, with Cancel.
    case cutover
  }

  public let step: Step
  public let processes: [ProtectedOperation]

  public init(step: Step, processes: [ProtectedOperation]) {
    self.step = step
    self.processes = processes
  }

  /// The words the banner shows, plain, one idea per sentence.
  public var description: String {
    let names = RotationWait.cliHelperNames(processes)
    switch step {
    case .handoffRequest: return "Waiting for your CLI to finish \(names). Corc asks for a handoff after."
    case .launch: return "Waiting for your CLI to finish \(names) before the fresh session starts."
    case .cutover: return "Waiting for your CLI to finish \(names) before the switch. Your keys go nowhere until it finishes."
    }
  }
}

/// The words to show during the request phase. This is display state only: the phase and the
/// handoff's write, capture, and launch rules remain with the coordinator.
public enum RotationHandoffDisplay: Sendable, Equatable {
  case preparingRequest
  case writing
  case readyToLaunch
}

/// What the pane shows about rotation.
public struct RotationStatus: Sendable, Equatable {
  public let phase: RotationPhase
  /// Why a rotation is pending or running.
  public let reason: RotationReason?
  /// The forced threshold (or a hard limit, or a full context): Not Now no longer holds.
  public let isForced: Bool
  public let wait: RotationWait?
  /// The context is full (banner "Context is full"; Start Fresh Session when not automatic).
  public let isContextFull: Bool
  /// The session's last turn hit its usage limit: like a full one, it can't take input now.
  public let isLimitBlocked: Bool
  /// The last rotation that stopped before cutover, until the next one starts.
  public let lastRollback: RotationRollback?
  /// The journal can't be used: automation is off for this agent, and this says why (A23).
  public let automationOff: String?
  /// The saved handoff of the last rotation (Show Handoff).
  public let handoffFile: URL?
  /// What the last rotation's adopt still has to say (its saved entry or its Own copy's lock could not
  /// be written), until the next rotation starts.
  public let adoptWarning: String?
  /// What the last rotation's fresh session did not keep of its predecessor's settings, and why (Q119: bypass
  /// permissions on another account), until the next rotation starts.
  public let launchNote: String?
  /// The last rotation stopped background processes at the 90 % mark on its own: one line for the owner ("Rotated at 90%. Corc stopped npm."), until the next rotation starts.
  public let stoppedNote: String?
  /// How many rotation episodes closed on a live reading — no rotation due any more — in this coordinator. A
  /// rotation pending after one is news again (Q118, review-rq SHOULD-2).
  public let closedEpisodes: Int
  /// A rotation would be due, and a goal drives the session: it compacts by itself instead (G3). The pane notes it, with nothing to click.
  public let isGoalCompacting: Bool
  /// The session this one took over from was in Plan mode, which can't carry, and so nothing started the work here: it waits for the owner, and its banner stays until the owner types.
  public let isWaitingAfterPlanMode: Bool
  /// A fresh session waits for the owner's key, after Plan mode or on a handoff that said `waiting`: its banner stands until then. Only Plan's holds messages.
  public let isWaitingForOwner: Bool
  /// What a running rotation waits for now, before its next step (lane-mark7 item 3); nil while it waits for nothing of the kind.
  public let runWait: RotationRunWait?
  /// Which part of the handoff the current run has reached, even when its phase is unchanged.
  public let handoffDisplay: RotationHandoffDisplay
  /// The fresh session's hooks that its Continue has waited on for `RotationCoordinator.continueHoldWordsAfter` or more (lane-mark8 item 5): Continue still waits, and the banner
  /// says why. Empty while it waits on none that long.
  public let continueHeldBy: [ProtectedOperation]

  public init(
    phase: RotationPhase, reason: RotationReason? = nil, isForced: Bool = false, wait: RotationWait? = nil,
    isContextFull: Bool = false, isLimitBlocked: Bool = false, lastRollback: RotationRollback? = nil,
    automationOff: String? = nil, handoffFile: URL? = nil, adoptWarning: String? = nil, launchNote: String? = nil,
    closedEpisodes: Int = 0, isGoalCompacting: Bool = false, isWaitingAfterPlanMode: Bool = false, isWaitingForOwner: Bool? = nil,
    stoppedNote: String? = nil, runWait: RotationRunWait? = nil, handoffDisplay: RotationHandoffDisplay = .writing,
    continueHeldBy: [ProtectedOperation] = []
  ) {
    self.runWait = runWait
    self.handoffDisplay = handoffDisplay
    self.continueHeldBy = continueHeldBy
    self.phase = phase
    self.reason = reason
    self.isForced = isForced
    self.wait = wait
    self.isContextFull = isContextFull
    self.isLimitBlocked = isLimitBlocked
    self.lastRollback = lastRollback
    self.automationOff = automationOff
    self.handoffFile = handoffFile
    self.adoptWarning = adoptWarning
    self.launchNote = launchNote
    self.stoppedNote = stoppedNote
    self.closedEpisodes = closedEpisodes
    self.isGoalCompacting = isGoalCompacting
    self.isWaitingAfterPlanMode = isWaitingAfterPlanMode
    self.isWaitingForOwner = isWaitingForOwner ?? isWaitingAfterPlanMode
  }

  public static let nominal = RotationStatus(phase: .nominal)

  /// What the fresh session's banner says while its Continue waits on a hook of its CLI's own (`continueHeldBy`); nil while it waits on none that long. Plain, one idea per sentence.
  public var continueHoldWords: String? {
    guard !continueHeldBy.isEmpty else { return nil }
    return "Your CLI is still running \(RotationWait.cliHelperNames(continueHeldBy)). Corc sends Continue once \(RotationWait.isOneProcess(continueHeldBy) ? "it ends" : "they end")."
  }

  /// What the Done notification adds to its body: what the mark stopped, then what the fresh session did not keep.
  public var doneNote: String? {
    let note = [stoppedNote, launchNote].compactMap { $0 }.joined(separator: " ")
    return note.isEmpty ? nil : note
  }

  /// The Done banner carries a note the owner must still find when they come back (Chase, 2026-11-05: "a note in the morning"): what the 90 % mark stopped, or that Corc went on after 30 quiet
  /// minutes. That banner stays until they dismiss it (`RotationCoordinator.dismissDone`) or the next rotation starts. A restart forgets it, as it does the rest of this status.
  public var isNoteKept: Bool {
    stoppedNote != nil || launchNote?.contains(CodexSubAgentDoubt.wentOn) == true
  }
}
