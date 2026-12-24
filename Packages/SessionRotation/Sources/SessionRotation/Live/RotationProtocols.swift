import struct AgentSignalsCore.CodexPermissions
import enum AgentSignalsCore.HandoffMark
import struct AgentSignalsCore.SessionDependents
import enum AgentSignalsCore.TurnSettle
import enum AgentSignalsCore.UnsentInput
import AgentStateCore
import Foundation
import SessionAllocation

/// What came of one automation write (§3.5).
public enum RotationWriteOutcome: Sendable, Equatable {
  /// The CLI recorded the prompt (A11).
  case recorded
  /// Nothing was typed: the verdict held under the write lock.
  case held(String)
  /// Typed and sent, but not recorded in 5 s; the pane's breaker is open.
  case uncertain
  /// Typed, and no Enter went (no echo, or the Enter held): the text may still be in the box, and the pane's breaker is open.
  case leftInTheBox
}

/// The live pane, as rotation drives it (S3 #4). F3 conforms over the signals service, the
/// `PaneInjector` (the only automation writer) and the I1c retire path.
public protocol RotationSessionControl: Sendable {
  /// One line through the injector: a preface paste, then the guarded Enter. Never a raw keystroke.
  /// `lease` is the arbiter's grant for this write: the injector lets the lease holder through its own
  /// rotation hold, and holds every other writer.
  func write(_ line: String, to agent: AgentRef, lease: AutomationLease) async -> RotationWriteOutcome
  /// The rotation hold (from `requestingHandoff`, I7): no other automation write reaches `agent`.
  func hold(_ agent: AgentRef) async
  func release(_ agent: AgentRef) async
  /// `agent` is the fresh session that lost Plan mode, and it waits for the owner (CX8): Corc's typed messages hold there. No default: a wrapper that forgot to
  /// forward it would let a message start a turn in default mode.
  func setPlanModeWait(_ isWaiting: Bool, of agent: AgentRef) async
  /// `paused`: the pane takes no input from Chase either.
  func lockInput(_ agent: AgentRef) async
  func unlockInput(_ agent: AgentRef) async
  /// What Chase left in `agent`'s prompt that the CLI never took (CT-76): ending the pane now would lose
  /// it — typed text, or an Enter whose prompt Corc never saw go in (a `/` command, lane-cx3 S3).
  /// Asked after `lockInput`, so no key lands after the answer. Fail safe: a key that may only have
  /// answered a dialog counts. No default: a wrapper that forgot to forward it would answer "no draft".
  func unsentInput(_ agent: AgentRef) async -> UnsentInput?
  /// The background processes under `agent`'s CLI now (I4, A22): what retire would stop. Asked again
  /// right before the cutover (review-f3 B3). No default, for the same reason.
  func backgroundProcesses(of agent: AgentRef) async -> [ProtectedOperation]
  /// What `agent`'s CLI started for itself that runs now, one per tree, whenever it was born: what it started outside the agent's turns, like a Stop hook, a Notification hook,
  /// Codex's `notify` or a server it restarted while idle (headed-89 U6, lane-mark6 item 1), and every `git` in those trees. Never among `backgroundProcesses`. The run waits for them
  /// before the fresh session starts and again right before the cutover, each for its own wait (`RotationCoordinator.helperWaitLimit`), and never stops one: one that outlives it sends
  /// the run back to a banner that names it as the CLI's (lane-mark4 item 1). No default: a wrapper that forgot to forward it would answer "none", and retire would end a hook that
  /// still runs.
  func helpersInFlight(of agent: AgentRef) async -> [ProtectedOperation]
  /// Of those, what `agent`'s CLI started at the end of its last turn that still runs (lane-mark6 item 7): Claude's Stop hooks. While one runs Claude queues what is typed, so no
  /// handoff request and no Continue goes in until they end. No default, as `helpersInFlight`: one that answered "none" would type into the Stop phase.
  func stopPhaseProcesses(of agent: AgentRef) async -> [ProtectedOperation]
  /// The teammates, background sub-agents and scheduled tasks `agent`'s session still has, read on a fresh drain
  /// (review-install S1): what retire would end with the process. Asked right before the cutover. None for a
  /// Codex session and for a pane Corc doesn't watch. No default: a wrapper that forgot to forward it
  /// would answer "none".
  func dependents(of agent: AgentRef) async -> SessionDependents
  /// Whether a turn runs in `agent`'s pane, or may still start on its own, read on a fresh drain — never a
  /// timer's last one: a Codex goal starts its next turn 7 ms after `task_complete` (C0b2 R5). The last
  /// look before the cutover. An open Claude turn runs, however it started: a teammate's idle notice starts one
  /// with no prompt for A9 to hear (review-install MUST-1, review-rot4). `handoff`: when this run's handoff was
  /// taken — anything a Claude pane's own main chain did after that is `activitySinceHandoff`, a turn that
  /// came and went too. `.settled` for a pane Corc doesn't watch. No default: a wrapper that forgot to
  /// forward it would answer "settled".
  func turnSettle(of agent: AgentRef, since handoff: HandoffMark) async -> TurnSettle
  /// Ends the generation's process tree by signal: SIGTERM, up to 3 s, then a SIGKILL sweep of the
  /// tracked descendants by pid and start time (A8). Never types `/exit`. True when it is gone.
  func end(_ agent: AgentRef) async -> Bool
  /// Retire's end of a predecessor after a won cutover (lane-mark14 item 5): `end(_:)`, with what it left running for a `git`. The run's stopped note names what it ended, not
  /// what the whole tree did. The default leaves nothing out: a control that forgot says the note as before.
  func retire(_ agent: AgentRef) async -> RetireOutcome
  /// Launch recovery (I8): ends the process with this saved identity, only if the pid still has that
  /// start time. True when no such process runs any more.
  func end(process: AgentProcessIdentity) async -> Bool
  /// The owner's Rotate Anyway on the hold of a hook that keeps the CLI in its Stop phase (lane-mark12 item 9): ends the hook with this identity and its tree, as `end(process:)`
  /// does, but never a `git` (lane-mark13 item 1): with one anywhere in that tree it sends no signal at all, and one that starts during the grace stops every further signal. True
  /// when nothing of it runs any more; false when it was left running, and the click tries again at the next look. The default ends nothing: a control that forgot stalls, never
  /// kills.
  func endHook(_ process: AgentProcessIdentity) async -> Bool
  /// The owner's Rotate Anyway passed a Codex sub-agent Corc can't tell has ended: this rotation's handoff request may go
  /// over that one doubt (CX8). The rotation hold's end takes it back. The default passes nothing: a control that forgot holds.
  func passSubAgentDoubt(_ agent: AgentRef) async
  /// A look at `agent`'s input box now reads across a change of its terminal's size, so what it can't read says nothing yet (CX8d). The default says no: `unsentInput`'s answer stands, and a
  /// control that forgot stops on it. It fails closed.
  func isLookAcrossResize(_ agent: AgentRef) async -> Bool
  /// `agent` is a Codex session, and Type into Codex sessions is off now (CX8d). A launch would fail in wrong words, so the run stops before one, in its own. The default says no: the launch's
  /// own refusal stands.
  func isTypingOff(_ agent: AgentRef) async -> Bool
}

/// What retire's end of a predecessor did (lane-mark14 items 3 and 5).
public struct RetireOutcome: Sendable, Equatable {
  /// Nothing of the old session's tree runs any more. Only then does the journal say `.retired`.
  public let isEnded: Bool
  /// What the end left running for a `git`, by pid: each target with a `git` in its tree, and the CLI itself while a `git` ran where its end would reach it. Corc never stops git.
  public let leftForGit: Set<Int32>
  /// Everything the end signalled ended: only what it left for a `git` still runs. The stopped note names what was stopped only then, as it did only for `isEnded`.
  public let isEndedButForGit: Bool
  /// lane-mark15 item 3: each process the end sent SIGTERM while it still ran, by pid; the note names a stopped process only when it is here. nil: not known (a control that
  /// never says), and the note names as before.
  public let signalled: Set<Int32>?
  /// lane-mark15 item 1: the old CLI itself is held for a `git` (stopped, or left running): it ends once that `git` does. The note says so.
  public let isOldSessionHeld: Bool

  public init(isEnded: Bool, leftForGit: Set<Int32> = [], isEndedButForGit: Bool? = nil, signalled: Set<Int32>? = nil, isOldSessionHeld: Bool = false) {
    self.isEnded = isEnded
    self.leftForGit = leftForGit
    self.isEndedButForGit = isEndedButForGit ?? isEnded
    self.signalled = signalled
    self.isOldSessionHeld = isOldSessionHeld
  }
}

extension RotationSessionControl {
  public func retire(_ agent: AgentRef) async -> RetireOutcome { RetireOutcome(isEnded: await end(agent)) }
  public func endHook(_ process: AgentProcessIdentity) async -> Bool { false }
  public func passSubAgentDoubt(_ agent: AgentRef) async {}
  public func isLookAcrossResize(_ agent: AgentRef) async -> Bool { false }
  public func isTypingOff(_ agent: AgentRef) async -> Bool { false }
}

/// What the successor launches with.
public struct SuccessorLaunchRequest: Sendable, Equatable {
  /// The successor: same agent, the next generation.
  public let successor: AgentRef
  /// The generation it takes over from; the successor runs in the same folder or Own copy.
  public let predecessor: AgentRef
  public let target: RotationTarget
  /// The initial-prompt argument (A7).
  public let kickoff: String
  /// The kickoff and its built handoff went by this one answer about Corc's message tools (they may
  /// point at `read_messages`, or say the session has none): a launch that would start with other tools —
  /// without them (review-f3b MF-2) or with them (K1) — must not start.
  public let expectsMessageTools: Bool
  /// The predecessor's permission mode at the run's start, for the successor to keep (Q119); nil: the owner's
  /// default. The launcher passes only a mode its CLI takes, and none to another vendor.
  public let permissionMode: String?
  /// A Codex session's reasoning effort, for a successor on the session's own model (`CarriedSession.effort`, Q119, CX8); nil:
  /// the account's default. The launcher passes only a word its CLI can take, and none to another vendor.
  public let effort: String?
  /// A Codex session's permission mode, as far as it carries (`RotationCoordinator.carriedCodexPermissions`, Q119). Nil for any other target. The launcher passes only the words its CLI takes.
  public let codexPermissions: CodexPermissions?
  /// The target is the session's own account and model — the one it runs now, a `/model` change carried (Q119) —
  /// not one the owner picked or a move chose: the successor keeps its predecessor's name and number (K2), though its
  /// model may be the CLI's full id.
  public let keepsName: Bool

  public init(
    successor: AgentRef, predecessor: AgentRef, target: RotationTarget, kickoff: String, expectsMessageTools: Bool = false,
    permissionMode: String? = nil, keepsName: Bool = false, effort: String? = nil, codexPermissions: CodexPermissions? = nil
  ) {
    self.successor = successor
    self.predecessor = predecessor
    self.target = target
    self.kickoff = kickoff
    self.expectsMessageTools = expectsMessageTools
    self.permissionMode = permissionMode
    self.keepsName = keepsName
    self.effort = effort
    self.codexPermissions = codexPermissions
  }
}

/// A launched successor in its hidden pane.
public struct SuccessorHandle: Sendable, Equatable {
  public let agent: AgentRef
  public let paneID: UUID
  /// Saved in the journal so launch recovery can end a survivor (I8).
  public let process: AgentProcessIdentity?
  /// Known at launch for Claude (`--session-id`); a Codex rollout binds later.
  public let conversation: ConversationID?

  public init(agent: AgentRef, paneID: UUID, process: AgentProcessIdentity?, conversation: ConversationID?) {
    self.agent = agent
    self.paneID = paneID
    self.process = process
    self.conversation = conversation
  }
}

/// What came of an adopt.
public enum AdoptOutcome: Sendable, Equatable {
  /// The successor took the cell. `warning`: something the pane should still say (its saved entry or
  /// its Own copy's lock could not be written), in plain words.
  case adopted(warning: String?)
  /// The successor could not take the cell, and why: the predecessor must not be ended.
  case refused(String)
}

/// Starts and adopts successors (I1c: hidden pane, adopt).
public protocol SuccessorLauncher: Sendable {
  /// A real pane nobody sees until adopt (A6), with `kickoff` as its initial prompt. Throws when it
  /// does not start; the message is the plain reason.
  func launch(_ request: SuccessorLaunchRequest) async throws -> SuccessorHandle
  /// The conversation the successor is bound to now (a Codex rollout after its first turn).
  func boundConversation(of successor: SuccessorHandle) async -> ConversationID?
  /// The successor takes the predecessor's cell (after a won cutover). A refusal leaves the predecessor
  /// in its cell, and the rotation never ends it (review-i1c B4).
  func adopt(_ successor: SuccessorHandle, replacing predecessor: AgentRef) async -> AdoptOutcome
  /// Closes a hidden successor pane this launcher staged and has not adopted, ending its process tree
  /// by signal; any other id (a shown pane, the predecessor's) is left alone. Used for a launch whose
  /// process identity can't be trusted. True when no such staged pane runs any more.
  func discard(_ paneID: UUID) async -> Bool
  /// Why a successor on `target` could never start for `predecessor` — asked before anything is held,
  /// typed or started, so the rotation stops up front with this reason (a Codex successor in a folder
  /// Codex's config does not trust would wait at its trust dialog, C0b delta 9). nil: it may try. No
  /// default: a wrapper that forgot to forward it would answer "no refusal" (review-cxw M1).
  func launchRefusal(for target: RotationTarget, replacing predecessor: AgentRef) async -> String?
  /// Whether a successor on `target` for `predecessor` launches with Corc's message tools
  /// (`read_messages`) — asked before its kickoff is written. A kickoff for one without them names no
  /// messages: "read them with read_messages" would send it to the user's own same-named server, or to a
  /// tool it doesn't have (review-cx D2). No default, like `launchRefusal`.
  func launchesWithMessageTools(for target: RotationTarget, replacing predecessor: AgentRef) async -> Bool
  /// The folder a successor for `predecessor` starts in: the predecessor's own folder or Own copy. Asked only for a kickoff that names a process the mark stops, so the fresh session checks
  /// this project's processes alone (headed-89 U8). nil when unknown: the kickoff then names no folder. No default, like `launchRefusal`.
  func launchFolder(replacing predecessor: AgentRef) async -> String?
}

/// Which turn to wait for.
public enum TurnSelector: Sendable, Equatable {
  /// The turn whose recorded prompt holds this nonce: the handoff request's turn.
  case promptHolding(String)
  /// The generation's first turn: a successor's kickoff.
  case first
}

/// Why a turn failed (§3.4 failed-turn table).
public enum TurnFailure: Sendable, Equatable {
  case usageLimit
  /// `invalid_request` and "Prompt is too long", both (R-C8).
  case contextFull
  /// The CLI process exited before the turn ended: it never will.
  case sessionEnded
  case other(String)
}

/// How a turn ended.
public enum TurnEnd: Sendable, Equatable {
  /// `Stop.last_assistant_message` (Codex: `task_complete.last_agent_message`).
  case finished(String)
  case failed(TurnFailure)
  /// The turn is over, and it took in another prompt while it ran (Claude folds a prompt typed or a
  /// notification delivered mid-turn into the running turn, V1i N(b)): its reply may answer that prompt,
  /// so it is no reply to the one asked for, and none will come.
  case tookInAnotherPrompt
  /// The turn gave the reply asked for at an earlier `Stop` and then went on under the same prompt — for a
  /// teammate's notice or message, a Stop hook, or work of its own — and its end holds no such reply. What the
  /// agent learned or did since is not in the earlier reply, so that one is never taken: the agent's own turn
  /// went on, as when Claude starts a turn by itself.
  case wentOnAfterItsReply
}

/// The handoff watcher (S3 #4): the end of a turn and its final text. The coordinator owns the
/// deadline; a conformer waits as long as asked and returns promptly when its task is cancelled.
public protocol TurnEndSource: Sendable {
  func turnEnd(of agent: AgentRef, _ turn: TurnSelector) async throws -> TurnEnd
}

/// Saves handoffs and kickoffs (`agents/<id>/handoffs/`, §3.7).
public protocol HandoffArchive: Sendable {
  func save(_ text: String, of agent: AgentRef, kind: HandoffKind) async throws -> URL
}

/// Collects a built handoff's inputs from the transcript and git (F3 #8).
public protocol HandoffInputCollector: Sendable {
  func collect(for agent: AgentRef) async throws -> HandoffBuilderInput
}

/// The message ledger, as rotation needs it (S2 owns it).
public protocol RotationMessages: Sendable {
  /// Delivered-but-unconfirmed messages of `agent`, for the kickoff.
  func unconfirmed(for agent: AgentRef) async -> [UnconfirmedMessage]
  /// The won cutover: queued messages move to `to` (I2). Called only after the CAS won.
  func cutoverWon(agent: AgentID, from: Generation, to: Generation) async
}

/// The time source for every deadline (handoff 10 min, readiness 5 min).
public protocol RotationClock: Sendable {
  func now() -> Date
  /// Returns at `deadline`; throws `CancellationError` when its task is cancelled first.
  func sleep(until deadline: Date) async throws
}

public struct SystemRotationClock: RotationClock {
  public init() {}

  public func now() -> Date { Date() }

  public func sleep(until deadline: Date) async throws {
    let seconds = deadline.timeIntervalSinceNow
    guard seconds > 0 else { return }
    try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
  }
}
