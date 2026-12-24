import struct AgentSignalsCore.CodexPermissions
import struct AgentSignalsCore.SessionDependents
import AgentStateCore
import Foundation

/// How far to trust a context reading (I6). The App labels readings (AgentSignalsCore); this package
/// only reads the label.
public enum ContextConfidence: String, Codable, Sendable, Equatable {
  /// The provider's own percent and window from this session.
  case exact
  /// Derived by Corc (after a compaction; an unchecked CLI version).
  case estimated
  /// No new sample while Working for a while, or the tail lost its file.
  case stale
  /// No sample, no window source, or a malformed record.
  case unavailable
}

/// Where a reading came from.
public enum ReadingSource: String, Codable, Sendable, Equatable {
  /// Claude's status-line data.
  case statusLine
  /// Transcript `usage` tokens (no window).
  case transcript
  /// Codex rollout `token_count`.
  case rollout
  /// `postTokens` after a compaction.
  case compaction
}

/// One context reading of one generation.
public struct RotationReading: Sendable, Equatable {
  public let generation: Generation
  /// Used fraction of the window; nil when no window is known.
  public let fraction: Double?
  public let usedTokens: Int?
  public let windowTokens: Int?
  public let confidence: ContextConfidence
  public let source: ReadingSource
  /// Taken after the generation's last clean turn end.
  public let isAfterLastTurnEnd: Bool

  public init(
    generation: Generation, fraction: Double?, usedTokens: Int?, windowTokens: Int?,
    confidence: ContextConfidence, source: ReadingSource, isAfterLastTurnEnd: Bool
  ) {
    self.generation = generation
    self.fraction = fraction
    self.usedTokens = usedTokens
    self.windowTokens = windowTokens
    self.confidence = confidence
    self.source = source
    self.isAfterLastTurnEnd = isAfterLastTurnEnd
  }

  /// A reading the fraction and token paths may trust: exact or estimated. A stale or unavailable
  /// reading never fires a rotation off its number (I6); the budget path carries such a session.
  public var isLive: Bool { confidence == .exact || confidence == .estimated }

  /// The reading-based context-full trigger (§3.4, Gate FINAL #2): used tokens meet or pass the window,
  /// and only on an exact status-line reading of `current`, taken after its last clean turn end. An
  /// estimated (an unchecked Codex version, a Claude pane whose self-check can't vouch for it) or stale reading only
  /// forces a normal rotation. The percent must agree (`fullFractionFloor`): a hand-edited spool line with tokens
  /// equal to the window and an exact 5% is no full context (review-f3 round 3 N2, as the input machine's own rule).
  public func showsFullWindow(of current: Generation) -> Bool {
    guard confidence == .exact, source == .statusLine, generation == current, isAfterLastTurnEnd,
          let used = usedTokens, let window = windowTokens, window > 0
    else { return false }
    return used >= window && (fraction.map { $0 >= Self.fullFractionFloor } ?? true)
  }

  /// The least used fraction that agrees with tokens at or past the window: AgentSignalsCore's
  /// `ContextReading.fullPercentFloor` (95), as a fraction.
  public static let fullFractionFloor = 0.95
}

/// The agent's input state as the rotation needs it. The App maps AgentSignalsCore's input state and
/// injection verdict into it; `atPrompt` is the positive at-prompt verdict (§3.4), never quiet output.
public enum RotationInputState: Sendable, Equatable {
  /// The injection verdict is allowed.
  case atPrompt
  /// Any other hold, with the verdict's reason ("agent is working", "you are typing in this session").
  case busy(String)
  /// Not at its prompt in the verdict's sense, and no turn runs: `words` say what it waits for (CX8g).
  case idleHold(String)
  /// The last turn hit a usage limit (A1).
  case limitBlocked
  /// The context is full: "Prompt is too long" on the main chain (fold B).
  case contextExhausted
  /// The last turn ended with another error.
  case turnFailed
  /// A Codex pane before its first `task_complete`.
  case beforeFirstTurn
  /// The CLI process is gone.
  case exited
}

/// What one of the CLI's own processes is, as the scan tells it by when it was born (lane-mark8 item 2). Corc stops neither on its own.
public enum CLIOwnKind: String, Sendable, Equatable {
  /// A hook it runs at one of its events, born in one batch with Corc's own hook run there. A run waits for each one 5 minutes from its own first sighting (lane-mark9 item 4), then goes
  /// back named, ending nothing: only Rotate Anyway ends it.
  case hook
  /// What it started between the agent's turns: a server it restarted, an updater, its own background work, or an owner's hook Corc has no stamp for (an event Corc's helper isn't
  /// registered for, a helper line that was lost). Held as a hook is (lane-mark9 item 2): waited for, then the run goes back named, and the safe point holds while it runs. Corc never
  /// ends it: only Rotate Anyway does. A server that never ends holds until that click (CT-260, ruled 2026-11-06: hold until the owner clicks).
  case betweenTurns
}

/// A descendant process or the git index lock that holds a rotation (I4, A22).
public struct ProtectedOperation: Sendable, Equatable, Hashable {
  public enum Kind: String, Sendable, Equatable {
    case process
    case gitIndexLock
  }

  public let kind: Kind
  /// The process name, or the lock file path.
  public let name: String
  public let pid: Int32?
  /// The process it runs under, as the scan read it; nil when unknown, and for the lock. It says what a job started, and what a shell runs. Which process this is stays its kind, name and pid:
  /// two entries that differ only here are the same one.
  public let parent: Int32?
  /// What the CLI started for itself, as the scan tells it (lane-mark8 item 2): a hook, or what it started between the agent's turns; nil for the agent's work, `git` and the lock. Like
  /// `parent`, it is no part of which process this is.
  public let cliOwn: CLIOwnKind?
  /// When the process started, by the kernel (microseconds since 1970, as the scan reads it); nil when unknown, and for the lock. No part of `==` either: a record that must tell a
  /// pid another process reused apart keys by `identity` (lane-mark9 item 5).
  public let startMicroseconds: UInt64?
  /// A hook of the newest turn's own end batch (Claude's Stop hooks), as the scan's Stop phase tells it: born within its reach of that turn's `Stop` or `StopFailure` stamp (lane-mark13,
  /// headed-mark4's Rotate Anyway kill). Only such a hook keeps the CLI in its Stop phase, so only it may be ended at Rotate Anyway's click. No part of `==` either.
  public let isTurnEndHook: Bool

  public init(
    kind: Kind, name: String, pid: Int32? = nil, parent: Int32? = nil, cliOwn: CLIOwnKind? = nil, startMicroseconds: UInt64? = nil, isTurnEndHook: Bool = false
  ) {
    self.kind = kind
    self.name = name
    self.pid = pid
    self.parent = parent
    self.cliOwn = cliOwn
    self.startMicroseconds = startMicroseconds
    self.isTurnEndHook = isTurnEndHook
  }

  /// One process for good, by its pid and its start time: a pid another process reuses comes with a new start (lane-mark9 item 5). Its name stays out: a shell that `exec`s its
  /// command is one process with a new name.
  public struct Identity: Hashable, Sendable {
    public let kind: Kind
    public let pid: Int32?
    public let startMicroseconds: UInt64?
  }

  public var identity: Identity { Identity(kind: kind, pid: pid, startMicroseconds: startMicroseconds) }

  public static func == (lhs: ProtectedOperation, rhs: ProtectedOperation) -> Bool {
    lhs.kind == rhs.kind && lhs.name == rhs.name && lhs.pid == rhs.pid
  }

  public func hash(into hasher: inout Hasher) {
    hasher.combine(kind)
    hasher.combine(name)
    hasher.combine(pid)
  }

  /// What the 90 % mark stops on its own, as Rotate Anyway would (`RotationTriggerPolicy.isAtTheMark`). Corc never stops git on its own, and the index lock is never stopped at all. A process with no pid can't be passed.
  public var isStoppedAtTheMark: Bool {
    kind == .process && pid != nil && !isGit
  }

  /// `git`, one of its helpers like `git-remote-https`, or its index lock.
  public var isGit: Bool {
    kind == .gitIndexLock || name == "git" || name.hasPrefix("git-")
  }

  /// The shells a command runs under, by their executable's name: Claude's Bash tool runs each command in the user's own shell.
  static let shellNames: Set<String> = ["zsh", "bash", "sh", "dash", "fish", "ksh", "tcsh", "csh"]

  /// `operations` as the owner and a session read them: a shell whose only live child is in the list gives way to it, so `sleep 900` that Claude's Bash tool runs is one job, sleep, not zsh
  /// and sleep (headed-89 U6). A shell with no live child, or with more than one, shows as itself. Words and counts only: Rotate Anyway and the mark still pass every entry.
  public static func shown(_ operations: [ProtectedOperation]) -> [ProtectedOperation] {
    operations.filter { operation in
      guard operation.kind == .process, shellNames.contains(operation.name), let pid = operation.pid else { return true }
      return operations.filter { $0.parent == pid }.count != 1
    }
  }

  /// A process holds only once two scans this far apart saw it (review-f3 round 3 N3): `/bin/sh` execs a
  /// single command, so a status-line or hook run shows as its command for a moment, not as `sh`.
  public static let heldAfter: TimeInterval = 2
}

/// Why a session's reading can't be read now, though it will be again at the next turn's count. Such a session is not one with no reading, which the budget carries.
public enum ReadingPause: Sendable, Equatable {
  /// The CLI compacted, and the size shows only at the next turn (Q117: the owner's `/compact` makes nothing due). A compaction the CLI started by itself still rotates.
  case compactedNoNumberYet
  /// An Enter went in with no prompt record since the last count: `/new` or `/resume` may have changed the thread under the reading. Nothing rotates on it.
  case enterSinceLastCount
}

/// The current generation's work so far, for the budget and compaction triggers.
public struct GenerationWork: Sendable, Equatable {
  /// Completed turns of this generation: a successor's readiness turn is turn 1.
  public let turns: Int
  public let workingTime: TimeInterval
  /// The CLI compacted this generation's context on its own. The owner's own `/compact` keeps the session and is
  /// not counted (Chase's Q117, 2026-10-12).
  public let compacted: Bool

  public init(turns: Int, workingTime: TimeInterval, compacted: Bool) {
    self.turns = turns
    self.workingTime = workingTime
    self.compacted = compacted
  }

  public static let none = GenerationWork(turns: 0, workingTime: 0, compacted: false)
}

/// What a fresh session keeps of the session it takes over from (Chase's Q119, 2026-10-12): the model it runs on
/// now, when that is not the one it started on (a `/model` change), and its permission mode now (plan mode, auto
/// mode). nil when the session never said: the fresh session then starts as before — on the model the session
/// started on, in the owner's default mode. Which modes a launch may pass is the launcher's to check. `effort`: a Codex
/// session's reasoning effort now (CX8; Claude's stays with its environment). It goes with the session's own model: a move
/// to a model the owner or F5 picked starts on that model's default.
public struct CarriedSession: Sendable, Equatable {
  public let model: String?
  public let permissionMode: String?
  public let effort: String?
  /// A Codex session's permission mode: its approval policy and sandbox (Q119; CX8's review, F5). Claude's is `permissionMode`.
  public let codexPermissions: CodexPermissions?
  /// A Codex session's newest turn ran in Plan mode, by its record. No launch can start a fresh session there (0.166.0), so it can't carry: the fresh session gets no "Continue", and the pane says why. It's only as new as that turn: Shift-Tab writes no record, so the next turn's record is what changes it.
  public let isPlanMode: Bool
  /// A Codex session's status row says Plan mode at this look (`CodexScreenReader.showsPlanMode`). The row is the word for a Shift-Tab with no turn since. A look that can't see the row says no here, and says nothing: a run keeps what the row last said (`RotationRun.hasSeenPlanRow`).
  public let isPlanModeShown: Bool

  public init(
    model: String? = nil, permissionMode: String? = nil, effort: String? = nil, codexPermissions: CodexPermissions? = nil, isPlanMode: Bool = false, isPlanModeShown: Bool = false
  ) {
    self.model = model
    self.permissionMode = permissionMode
    self.effort = effort
    self.codexPermissions = codexPermissions
    self.isPlanMode = isPlanMode
    self.isPlanModeShown = isPlanModeShown
  }

  public static let none = CarriedSession()
}

/// What the limit rules (SessionAllocation v2) ask of rotation when their automatic settings are on.
public enum UsagePressure: Sendable, Equatable {
  /// Near the limit with a target that has room: rotation pending, agent-written handoff (PF2).
  case near(RotationTarget)
  /// At the limit with Keep working on: hand off now with the Corc-built handoff (PF1).
  case limit(RotationTarget)
}

/// Everything one decision needs, read fresh on every call (S3 #2): no fixed init constants.
public struct RotationObservation: Sendable, Equatable {
  /// The generation this observation is about. One that is no longer active is ignored.
  public let agent: AgentRef
  public let reading: RotationReading?
  public let work: GenerationWork
  public let input: RotationInputState
  public let protectedOperations: [ProtectedOperation]
  public let owner: OwnerCommand?
  public let usagePressure: UsagePressure?
  public let settings: RotationTrigger
  /// "Don't Rotate This Session" (P1-Q2).
  public let isOptedOut: Bool
  /// The session's teammates, background sub-agents and scheduled tasks, as far as it has said: a rotation
  /// ends them with its process, so one the owner did not ask for holds while there are any (review-install S1).
  public let dependents: SessionDependents
  /// What the fresh session keeps (Q119).
  public let carried: CarriedSession
  /// A goal drives this session now, so near a full context it compacts by itself and doesn't rotate (Chase's G3,
  /// 2026-11-01). Only a Codex session says so.
  public let isGoalDriven: Bool
  /// The reading can't be read now, and will be at the next turn's count. Only a Codex session says so.
  public let readingPause: ReadingPause?
  /// All that holds the pane is its size settling, so `input` says nothing new, and a wait keeps the words it has (CX8h). Only a Codex session says so.
  public let isSizeSettling: Bool
  /// How many Codex sub-agents Corc can't tell of it let go of now, after 30 quiet minutes (`CodexSubAgentDoubt`). `dependents` no longer counts them. A run that starts on this passes them, as Rotate Anyway would, for that run only.
  public let subAgentDoubtsLetGo: Int
  /// The CLI's own helpers that run now, as the tick's scan read them (OrchestrationCore's `ProtectedOperationScan.helpersInFlight`): never a hold on their own. A run that went back
  /// for one that outlived its wait holds at the safe point while this still lists it (`RotationEpisode.heldHelpers`, lane-mark4 item 1).
  public let cliHelpers: [ProtectedOperation]
  /// Of those, what the CLI started at the end of the agent's last turn that still runs, as the tick's scan read it (OrchestrationCore's `ProtectedOperationScan.stopPhase`):
  /// Claude's Stop hooks. A run types nothing while one runs (`settleStopPhase`), so a wait for a pane busy meanwhile says so (lane-mark10 item 8). Never a hold on its own.
  public let stopPhase: [ProtectedOperation]

  public init(
    agent: AgentRef,
    reading: RotationReading? = nil,
    work: GenerationWork = .none,
    input: RotationInputState,
    protectedOperations: [ProtectedOperation] = [],
    owner: OwnerCommand? = nil,
    usagePressure: UsagePressure? = nil,
    settings: RotationTrigger = RotationTrigger(),
    isOptedOut: Bool = false,
    dependents: SessionDependents = .none,
    carried: CarriedSession = .none,
    isGoalDriven: Bool = false,
    readingPause: ReadingPause? = nil,
    isSizeSettling: Bool = false,
    subAgentDoubtsLetGo: Int = 0,
    cliHelpers: [ProtectedOperation] = [],
    stopPhase: [ProtectedOperation] = []
  ) {
    self.agent = agent
    self.reading = reading
    self.work = work
    self.input = input
    self.protectedOperations = protectedOperations
    self.owner = owner
    self.usagePressure = usagePressure
    self.settings = settings
    self.isOptedOut = isOptedOut
    self.dependents = dependents
    self.carried = carried
    self.isGoalDriven = isGoalDriven
    self.readingPause = readingPause
    self.isSizeSettling = isSizeSettling
    self.subAgentDoubtsLetGo = subAgentDoubtsLetGo
    self.cliHelpers = cliHelpers
    self.stopPhase = stopPhase
  }

  /// The context is full: the input state says so, or a trusted reading does (fold B).
  public var isContextFull: Bool {
    input == .contextExhausted || reading?.showsFullWindow(of: agent.generation) == true
  }

  /// The reading's fraction when it is live and of this generation.
  var liveFraction: Double? {
    guard let reading, reading.isLive, reading.generation == agent.generation else { return nil }
    return reading.fraction
  }

  var liveTokens: Int? {
    guard let reading, reading.isLive, reading.generation == agent.generation else { return nil }
    return reading.usedTokens
  }
}
