import AgentSignalsCore
import Foundation
import SessionAllocation
import SessionRotation

/// What a banner is about, for a second surface that words it on its own (step 6 A0, MUST-3): Corc's bubble words
/// every ask from here, never from the banner's text. The kind says what happens and what a button would do; the
/// numbers are what its words fill in. The board keeps a banner's occurrence while its kind stays the same ask
/// (`PaneAutomationBannerKind.isSameAsk`) and only the numbers move (`PaneAutomationBoardState`).
public struct PaneAutomationBannerDetail: Sendable, Equatable {
  public let kind: PaneAutomationBannerKind
  public let numbers: PaneAutomationBannerNumbers

  public init(_ kind: PaneAutomationBannerKind, numbers: PaneAutomationBannerNumbers = .none) {
    self.kind = kind
    self.numbers = numbers
  }
}

/// Every kind of banner a service publishes, by its builder. A change of kind is a new ask (`isSameAsk`); a change
/// of numbers is the same ask, re-worded.
public enum PaneAutomationBannerKind: Sendable, Equatable {
  /// `RotationBanners`: where the rotation stands, and why it is due — the reason the coordinator recorded, nil
  /// with none (the pane's words read nil as the context). The reason makes a new ask only on a state whose words
  /// name it (`RotationBannerState.wordsNameTheReason`).
  case rotation(RotationBannerState, reason: RotationReason?)
  /// `RotationBanners.lockBanner`: the input stays locked until a restart lets launch recovery finish a handoff
  /// (review-f3 M1).
  case inputLockedUntilRestart
  /// `LimitWatchText`: a usage limit hit. `account`: the blocked account as the banner names it ("Claude", or
  /// "Claude Work" on a Mac with two Claude accounts). `handOffTo`: the account Hand Off moves the session to, when
  /// the banner offers it. `notes`: the notes its words add that ask Chase to act (`LimitBannerNote.isAsk`), in
  /// the words' order. The reset, when the words name one, and the notes that only inform are in the numbers.
  case limit(
    account: String, window: UsageLimitWindow, next: LimitBannerNext, handOffTo: String?, notes: [LimitBannerNote] = [])
  /// `LimitWatchText`: the failed-turn hold (I31).
  case lastTurnFailed
  /// `LimitWatchText`: the limit lifted and the session continued — on its own, or after a typed "continue". When
  /// is in the numbers.
  case limitContinued(account: String, onItsOwn: Bool)
  /// `FailoverText`: near a limit, the offer to hand off first (Hand Off · Not Now). The use is in the numbers.
  case nearLimit(account: String, window: UsageLimitWindow, handOffTo: String)
  /// `PausedVersionBanner`: Corc types nothing into the pane (A17). `pause`: why, as the write gate says it —
  /// a changed contract (H2), an unknown version, writes off; nil when only the user's Claude settings turned hooks off.
  /// `isHooksOff`: that note shows too, first.
  case automationPaused(WritePause?, isHooksOff: Bool)
  /// `PausedVersionBanner`: the gate allows the version now; a Relaunch uses it (lane-f6).
  case relaunchToUseVersion
  /// `MessagingService`: the loop guard holds new messages (A13; Keep Delivering). The count is in the numbers.
  case messageLoop
  /// `MessagingService`: the breaker — Corc couldn't confirm its last input (I1b B11).
  case breaker
  /// `AgentSignalsService`: the input is locked for a rotation's last step (I7).
  case inputLock

  /// The same ask as `other` (step 6 A0 F1): the board keeps the occurrence while this holds. A kind is the same ask
  /// when all it carries is the same, but for a rotation's reason on a state whose words never name it: the
  /// coordinator publishes a rollback with no reason, and the next observation brings the plan's back — the same
  /// words and buttons, so the same ask.
  public func isSameAsk(as other: PaneAutomationBannerKind) -> Bool {
    if case .limit(let account, let window, let next, let handOffTo, let notes) = self,
      case .limit(let otherAccount, let otherWindow, let otherNext, let otherHandOffTo, let otherNotes) = other
    {
      return account == otherAccount && window == otherWindow && handOffTo == otherHandOffTo && notes == otherNotes && next.isSameWait(as: otherNext)
    }
    guard case .rotation(let state, let reason) = self, case .rotation(let otherState, let otherReason) = other else {
      return self == other
    }
    return state == otherState && (reason == otherReason || !state.wordsNameTheReason)
  }
}

/// The numbers a banner's words fill in. None of them makes a new ask (`PaneAutomationBannerKind`).
public struct PaneAutomationBannerNumbers: Sendable, Equatable {
  /// The context percent a rotation for the context or its tokens names; the window's use near a limit.
  public let percent: Int?
  /// The message turns in a row the loop guard counted.
  public let count: Int?
  /// A time the words name: the end of a rotation's minimum notice; when a session continued after its limit.
  public let at: Date?
  /// A limit's reset as its banner shows it: a time, or a date 12 hours or more away.
  public let reset: LimitResetTime?
  /// What a rotation would end, or what keeps starting: teammates, sub-agents, background and scheduled tasks.
  public let dependents: SessionDependents?
  /// What a rotation waits for, or what keeps starting: background processes by name, and git's index lock. No
  /// process ids: a process the scan sees again is the same news.
  public let operations: [ProtectedOperation]
  /// The notes a limit banner's words add that only inform (`LimitBannerNote.isAsk` false), in the words' order.
  /// The notes that ask Chase to act are in the kind.
  public let notes: [LimitBannerNote]

  public static let none = PaneAutomationBannerNumbers()

  public init(
    percent: Int? = nil, count: Int? = nil, at: Date? = nil, reset: LimitResetTime? = nil,
    dependents: SessionDependents? = nil, operations: [ProtectedOperation] = [], notes: [LimitBannerNote] = []
  ) {
    self.percent = percent
    self.count = count
    self.at = at
    self.reset = reset
    self.dependents = dependents
    // As the banner names them: a job by its own name, not its shell's (`ProtectedOperation.shown`).
    self.operations = ProtectedOperation.shown(operations).map { ProtectedOperation(kind: $0.kind, name: $0.name) }
    self.notes = notes
  }
}

/// A sentence a limit banner's words add after its own (step 6 A0 F2), typed: a second surface never says "It
/// should continue at 3:10 PM" with no word that the handoff failed. A note that asks Chase to act (`isAsk`) is in
/// the kind, so it is a new ask; one that only says what Corc does, or why the session waits, is in the
/// numbers.
public enum LimitBannerNote: Sendable, Equatable {
  /// "The handoff didn't finish: <why>." (`LimitResponder.fallBack`): the session waits for the reset, with no
  /// Hand Off — the same move would fail the same way.
  case handOffFailed(why: String)
  /// The typed resume's failed outcome and line; it never types again for this reset (I14).
  case typedContinueFailed(LimitContinueFailure, resume: LimitResume = .continueLine)
  /// "Typing “continue”…", or “/goal resume”: the one Codex resume (I14) while its outcome is not known.
  case typingContinue(LimitResume)
  /// "Corc types “continue” once this session can take it: <why>", or “/goal resume”: it's due, and the pane can't take it yet (CX5).
  case waitingForPane(why: String, resume: LimitResume = .continueLine)
  /// "Corc can't recognize this session's screen yet, so it isn't typing. It keeps checking." (CX5, I3, N8): no ask until the give-up.
  case screenNotCaptured
  /// "You paused this session's goal, so Corc types nothing here." (N10): the owner's own choice.
  case goalPausedByOwner
  /// "Corc stopped waiting to type “continue”. Continue by hand.", or “/goal resume”: the wait for a pane that could take it ran out (CX5, I1).
  case continueGaveUp(LimitResume)
  /// "Automatic handoff isn't running, so this session waits." (review-f4 B11).
  case automaticHandOffUnavailable
  /// Keep working with no account to take the session: why, account by account (`FailoverTargets.whyNone`).
  case noTarget(why: String)
  /// A limit with other accounts set up and none able to take the session (CT-269): "No other account has room for a
  /// Hand Off now." or the detail (`FailoverTargets.noRoomWhy`). Corc's bubble says it too.
  case noRoom(why: String)
  /// Keep working's own move may not start (`MoveBudget`, A15): "This session already moved 3 of 3 times today, so
  /// it waits." The owner's Hand Off stays.
  case automaticMoveRefused(MoveBudgetRefusal)

  /// Something Corc tried failed, and Chase must act.
  public var isAsk: Bool {
    switch self {
    case .handOffFailed, .typedContinueFailed, .continueGaveUp: true
    case .typingContinue, .waitingForPane, .screenNotCaptured, .goalPausedByOwner, .automaticHandOffUnavailable, .noTarget, .noRoom, .automaticMoveRefused: false
    }
  }
}

/// Where a rotation stands, as its banner says it (`RotationBanners`). The banner's buttons are the ones the state
/// offers; a state never changes what a button does.
public enum RotationBannerState: Sendable, Equatable {
  /// Rotation is off for this agent: the journal can't be used (`RotationStatus.automationOff`).
  case automationOff
  /// Due: a fresh session takes over at the next pause (Rotate Now, Not Now). The minimum notice's end, if one
  /// runs, is in the numbers; so is the percent of a rotation for the context.
  case dueAtNextPause
  /// Past the forced threshold: rotating at the next pause (Rotate Now). Numbers as `dueAtNextPause`.
  case rotatingAtNextPause
  /// Rotation is "Ask first": a fresh session takes over when the owner clicks Rotate Now.
  case askFirst
  /// Teammates, sub-agents or scheduled tasks still run, and rotating ends them (Rotate Anyway, Not Now).
  /// `isContextFull`: the words say so first. The dependents are in the numbers.
  case dependentsRunning(isContextFull: Bool)
  /// The context is full: Start Fresh Session, or /compact in the pane. `hold`: a hold the words add after it.
  case contextFull(hold: RotationWaitKind?)
  /// The context is full and the fresh session from the built handoff didn't start (Start Fresh Session, Show
  /// Details).
  case contextFullFailed(RotationRollback)
  /// Text typed and never sent, or an Enter whose prompt never showed, in a full session (Start Fresh Session).
  case unsentInputInFullSession(RotationRollback)
  /// The same in a session at its usage limit (Try Again).
  case unsentInputAtLimit(RotationRollback)
  /// The owner's own typing, or what he left unsent, stopped it (Try Again).
  case stoppedByYourInput(RotationRollback)
  /// The hold after two retried rollbacks (Try Again, Not Now). `isAtLimit`: the session's usage limit leads.
  case retryHold(RotationWaitKind, isAtLimit: Bool)
  /// "Rotation didn't finish" (Try Again and Show Details; Show Details only once the session ended). nil: it
  /// failed twice in a row and no failure is on record.
  case failed(RotationRollback?)
  /// A pending rotation's other wait, in its own words; no button.
  case waiting(RotationWaitKind)
  /// At the safe point: background processes or git's index lock (Cancel). `canRotateAnyway`: Rotate Anyway shows
  /// too, while every operation is a process — it stops processes, never git (PF13).
  case backgroundProcesses(canRotateAnyway: Bool)
  /// At the safe point: the CLI's own hook, or another of its helpers, that a run went back for still runs (lane-mark4 item 1). Corc ends none by its own choice: the rotation goes
  /// once it ends (Rotate Anyway, Cancel). Its names are in the numbers.
  case cliHelpersRunning
  /// At the safe point: a Codex session that has not finished a turn (Cancel).
  case firstTurn
  /// At the safe point with a full context: the handoff is built from the transcript (Cancel).
  case buildingHandoff
  /// At the safe point after the session kept working past its handoff (Q121; Cancel).
  case keptWorkingAtSafePoint
  /// At the safe point: rotating when the agent pauses (Cancel).
  case awaitingPause
  /// The handoff request runs (Cancel).
  case writingHandoff
  /// The fresh session starts. `canCancel`: before the cutover.
  case startingFreshSession(canCancel: Bool)
  /// Done (Show Handoff when one was saved); the banner goes by itself.
  case rotated
  /// Done, on another account: the identity change (F5); the banner goes by itself.
  case movedToAnotherAccount
  /// Done, either way, with a note the owner must still find when they come back (`RotationStatus.isNoteKept`): what the 90 % mark stopped, or that Corc went on after 30 quiet minutes. It stays
  /// until Dismiss or the next rotation (Dismiss, in Show Handoff's place): a new set of actions, so a new ask.
  case rotatedKeepingNote
  /// A goal drives the session, so it compacts by itself and doesn't rotate (G3). A note: no button.
  case goalCompactsItself
  /// The owner turned Type into Codex sessions off during the run, and it stopped before a launch (CX8d). A note: the toggle coming back lets it go again.
  case typingTurnedOff

  /// The words lead with the rotation's reason — "Context 72%", "This session has run for a long time"
  /// (`RotationBanners.lead`) — so a new reason is a new ask. No other state's words name it.
  public var wordsNameTheReason: Bool {
    switch self {
    case .dueAtNextPause, .rotatingAtNextPause, .askFirst: true
    case .automationOff, .dependentsRunning, .contextFull, .contextFullFailed, .unsentInputInFullSession,
      .unsentInputAtLimit, .stoppedByYourInput, .retryHold, .failed, .waiting, .backgroundProcesses, .cliHelpersRunning, .firstTurn,
      .buildingHandoff, .keptWorkingAtSafePoint, .awaitingPause, .writingHandoff, .startingFreshSession, .rotated,
      .movedToAnotherAccount, .rotatedKeepingNote, .goalCompactsItself, .typingTurnedOff:
      false
    }
  }
}

/// A `RotationWait` without its numbers, which go in the detail's numbers.
public enum RotationWaitKind: Sendable, Equatable {
  case notice
  case heldByOwner
  case askFirst
  case rotationOff
  case largeHandoff
  case hourlyLimit
  case pausedAfterFailures
  case stoppedByYourInput
  case goalKeepsWorking
  case backgroundTasksKeepWorking
  case keptWorkingAfterHandoff
  case processesKeepStarting
  case cliHelpersKeepRunning
  case dependentsKeepStarting
  case subAgentsRunning
  /// The input state's reason stays in the banner's words: it changes as the agent works, and no button follows it.
  case notAtPrompt
  /// The same with no turn running: its words stay in the banner too (CX8g).
  case idleHold
  case backgroundProcesses
  case cliHelpersRunning
  case firstTurn
  case sessionEnded
  case otherAutomation(ArbiterRefusal)

  public init(_ wait: RotationWait) {
    switch wait {
    case .notice: self = .notice
    case .heldByOwner: self = .heldByOwner
    case .askFirst: self = .askFirst
    case .rotationOff: self = .rotationOff
    case .largeHandoff: self = .largeHandoff
    case .hourlyLimit: self = .hourlyLimit
    case .pausedAfterFailures: self = .pausedAfterFailures
    case .stoppedByYourInput: self = .stoppedByYourInput
    case .goalKeepsWorking: self = .goalKeepsWorking
    case .backgroundTasksKeepWorking: self = .backgroundTasksKeepWorking
    case .keptWorkingAfterHandoff: self = .keptWorkingAfterHandoff
    case .processesKeepStarting: self = .processesKeepStarting
    case .cliHelpersKeepRunning: self = .cliHelpersKeepRunning
    case .dependentsKeepStarting: self = .dependentsKeepStarting
    case .subAgentsRunning: self = .subAgentsRunning
    case .notAtPrompt: self = .notAtPrompt
    case .idleHold: self = .idleHold
    case .backgroundProcesses: self = .backgroundProcesses
    case .cliHelpersRunning: self = .cliHelpersRunning
    case .firstTurn: self = .firstTurn
    case .sessionEnded: self = .sessionEnded
    case .otherAutomation(let refusal): self = .otherAutomation(refusal)
    }
  }
}

extension PaneAutomationBannerNumbers {
  /// The numbers a wait carries: a notice's end, the processes or the dependents it names.
  init(_ wait: RotationWait?, percent: Int? = nil) {
    switch wait {
    case .notice(let until)?: self.init(percent: percent, at: until)
    case .processesKeepStarting(let operations)?, .backgroundProcesses(let operations)?, .cliHelpersRunning(let operations)?,
      .cliHelpersKeepRunning(let operations)?:
      self.init(percent: percent, operations: operations)
    case .dependentsKeepStarting(let dependents)?, .subAgentsRunning(let dependents)?:
      self.init(percent: percent, dependents: dependents)
    case .heldByOwner?, .askFirst?, .rotationOff?, .largeHandoff?, .hourlyLimit?, .pausedAfterFailures?,
      .stoppedByYourInput?, .goalKeepsWorking?, .backgroundTasksKeepWorking?, .keptWorkingAfterHandoff?, .notAtPrompt?, .idleHold?,
      .firstTurn?, .sessionEnded?, .otherAutomation?, nil:
      self.init(percent: percent)
    }
  }
}

/// What a limit banner says happens next (`LimitBannerDetail` without its reset, which goes in the numbers).
public enum LimitBannerNext: Sendable, Equatable {
  /// Keep working moves the session now.
  case handingOff(to: String, model: String)
  /// Claude's own auto-continue should resume it at the reset.
  case shouldContinue
  /// Claude waits at its limit screen: the owner chooses in the pane.
  case limitScreen
  /// The stale path: Claude didn't continue on its own.
  case didNotContinue
  /// Corc types "continue" after the reset.
  case resumes
  /// The owner resumes after the reset.
  case resets
  /// The CLI gave no reset time.
  case resetUnknown
  /// The reset's time has passed, and the session still waits (CX5, I5).
  case resetPassed

  /// The same wait, as far as the owner has anything new to answer: the reset's time passing only re-words a wait for it.
  func isSameWait(as other: LimitBannerNext) -> Bool {
    func isWaitForTheReset(_ next: LimitBannerNext) -> Bool { next == .resumes || next == .resets }
    if self == .resetPassed { return other == .resetPassed || isWaitForTheReset(other) }
    return other == .resetPassed ? isWaitForTheReset(self) : self == other
  }

  init(_ detail: LimitBannerDetail) {
    switch detail {
    case .handingOff(let target, let model): self = .handingOff(to: target, model: model)
    case .shouldContinue: self = .shouldContinue
    case .limitScreen: self = .limitScreen
    case .didNotContinue: self = .didNotContinue
    case .resumes: self = .resumes
    case .resets: self = .resets
    case .resetUnknown: self = .resetUnknown
    case .resetPassed: self = .resetPassed
    }
  }
}

extension LimitBannerDetail {
  /// The reset its words name, if any.
  var reset: LimitResetTime? {
    switch self {
    case .shouldContinue(let reset), .resumes(let reset), .resets(let reset), .resetPassed(let reset): reset
    case .handingOff, .limitScreen, .didNotContinue, .resetUnknown: nil
    }
  }
}
