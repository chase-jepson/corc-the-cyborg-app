import AgentSignalsCore
import Foundation
import SessionAllocation
import SessionRotation

/// What one agent pane shows about its rotation (core-three §4, F3 #3): at most one banner on the
/// board's rotation slot, and the "Rotation held" badge. Pure; the wording is §4's.
public struct RotationPaneDisplay: Sendable, Equatable {
  public let banner: PaneAutomationBanner?
  public let badge: PaneAutomationBadge?

  public static let none = RotationPaneDisplay(banner: nil, badge: nil)
}

/// What the banner needs besides the coordinator's status.
public struct RotationBannerFacts: Sendable, Equatable {
  /// The pane's context percent, as its chip shows it; nil with no number.
  public let percent: Int?
  /// The Rotation setting. No words depend on it since Q115: a full context asks on every setting.
  public let mode: RotationMode
  /// When the status turned `rotated` (the Done banner shows 10 s from then).
  public let rotatedAt: Date?
  /// A saved handoff to show (Show Handoff).
  public let hasHandoff: Bool
  /// The identity change of a move to another account (F5, AP-8, I12): the Done banner says it instead,
  /// for `identityShows`.
  public let identity: String?
  /// Which CLI the session runs: the banner's words name what it did and what doesn't carry over.
  public let provider: Provider

  public init(
    percent: Int?, mode: RotationMode, rotatedAt: Date? = nil, hasHandoff: Bool = false, identity: String? = nil,
    provider: Provider = .claude
  ) {
    self.percent = percent
    self.mode = mode
    self.rotatedAt = rotatedAt
    self.hasHandoff = hasHandoff
    self.identity = identity
    self.provider = provider
  }
}

public enum RotationBanners {
  public static let doneShows: TimeInterval = 10
  /// The identity banner after a move to another account (F5) stays longer than Done: the cell's name,
  /// account and vendor changed (lane-f5 default, pending Chase).
  public static let identityShows: TimeInterval = 60
  public static let heldBadgeText = "Rotation held"

  /// `time`: a clock time as the pane shows it ("3:12 PM"). A banner with Rotate Anyway carries what that click answers: the wait it names, with its processes by identity
  /// (lane-mark13 item 4, `PaneAutomationBanner.rotateAnywayClick`).
  public static func display(
    _ status: RotationStatus, facts: RotationBannerFacts, time: (Date) -> String
  ) -> RotationPaneDisplay {
    let drawn = drawn(status, facts: facts, time: time)
    return RotationPaneDisplay(banner: drawn.banner?.answering(RotateAnywayClick(wait: status.wait)), badge: drawn.badge)
  }

  private static func drawn(
    _ status: RotationStatus, facts: RotationBannerFacts, time: (Date) -> String
  ) -> RotationPaneDisplay {
    if let off = status.automationOff {
      // A new agent's empty journal is no news; any other reason keeps automation off — after a refused
      // adopt or a lost cutover with the predecessor's input still locked (review-f3 M1).
      return off == noHistoryYet ? .none : shown(banner(offText(off), detail(.automationOff, status), tone: .problem))
    }
    switch status.phase {
    case .pending: return pending(status, facts: facts, time: time)
    case .awaitingSafePoint: return RotationPaneDisplay(banner: safePoint(status), badge: nil)
    case .requestingHandoff:
      // What the run waits for, before the request or before the launch, in its own words (lane-mark7 item 3).
      if let wait = status.runWait {
        return shown(running(wait.description, detail(.writingHandoff, status, PaneAutomationBannerNumbers(operations: wait.processes)), canCancel: true))
      }
      let words: String = switch status.handoffDisplay {
      case .preparingRequest: "Preparing to ask for a handoff…"
      case .writing: "Writing a handoff…"
      case .readyToLaunch: "Handoff received. Preparing the fresh session…"
      }
      return shown(running(words, detail(.writingHandoff, status), canCancel: true))
    case .spinningUp, .seeding, .awaitingReady, .paused: return shown(startingBanner(status, canCancel: true))
    case .cutover: return shown(startingBanner(status, canCancel: false))
    case .retiring:
      return shown(running("Finishing the handoff…", detail(.startingFreshSession(canCancel: false), status), canCancel: false))
    case .rotated: return shown(done(status, facts: facts))
    case .nominal, .rolledBack:
      let after = afterRollback(status, facts: facts)
      // The wait stands where no Done banner can: after a rotation of that session rolled back, or one that came due and went (R2).
      if after.banner == nil, status.isWaitingForOwner, let note = status.launchNote {
        let handoff = facts.hasHandoff ? [showHandoff] : []
        return RotationPaneDisplay(banner: banner(note, detail(.rotated, status), tone: .warning, buttons: handoff), badge: after.badge)
      }
      // Continue's hold stands where no Done banner can, as the wait above does (lane-mark8 item 5).
      if after.banner == nil, let held = status.continueHoldWords {
        return RotationPaneDisplay(banner: banner(held, detail(.rotated, status), tone: .warning), badge: after.badge)
      }
      return after == .none && status.isGoalCompacting ? shown(goalCompacting(status)) : after
    }
  }

  /// What the pane shows, with what Corc may do there now. With Type into Codex sessions off nothing observes a Codex pane, so a wait says nothing (`isWaitOverTyping`), and Try Again could start nothing: a
  /// stop stays readable with no such button, and Corc's bubble asks nothing (CX8d). Claude's panes are as before.
  public static func display(
    _ status: RotationStatus, facts: RotationBannerFacts, time: (Date) -> String, use: AgentAutomationUse
  ) -> RotationPaneDisplay {
    if isWaitOverTyping(status, provider: facts.provider, use: use) { return .none }
    let shown = display(status, facts: facts, time: time)
    guard facts.provider == .codex, use.reason != nil else { return shown }
    return RotationPaneDisplay(banner: shown.banner?.withoutButton(.tryAgain), badge: shown.badge)
  }

  /// A rotation that waited in a Codex pane, and the toggle went off (A15): nothing observes the pane now, so it can't start, and its banner's "a fresh
  /// session takes over" isn't true. The pane's pause banner says why. It comes back with the toggle. So does the goal's note, which no observation would take back.
  /// A run that has begun keeps its banner, and Claude's panes are as before.
  public static func isWaitOverTyping(_ status: RotationStatus, provider: Provider, use: AgentAutomationUse) -> Bool {
    guard provider == .codex, use.reason != nil else { return false }
    return status.phase == .pending || status.phase == .awaitingSafePoint || status.isGoalCompacting
  }

  /// G3: a goal-driven session near a full context compacts by itself. A note, with nothing to click (provisional words).
  static let goalCompactsItself = "Codex is working on a goal, so it compacts this session by itself instead of rotating."

  private static func goalCompacting(_ status: RotationStatus) -> PaneAutomationBanner {
    banner(goalCompactsItself, detail(.goalCompactsItself, status))
  }

  static let starting = "Starting a fresh session…"

  /// The coordinator's reason for an agent whose lineage is still empty (not a problem).
  public static let noHistoryYet = "This agent has no history yet."

  static func offText(_ reason: String) -> String {
    reason.contains("restart Corc") ? reason : "Rotation is off for this session: \(reason)"
  }

  /// The pane's input-lock banner while automation is off with the predecessor still locked — a refused
  /// adopt or a lost cutover: the lock lifts only when a restart lets launch recovery finish the handoff
  /// (review-f3 M1). nil otherwise: the signals service's own lock banner stands.
  ///
  /// lane-mark15 L1c (headed-mark6 R2): while the run waits at the switch for what the CLI started for itself (`RotationRunWait.Step.cutover`), the lock banner says what it waits
  /// for, with Cancel: live, a git under a passed hook held the switch 2:31 behind the plain lock words, with no button. Once that wait is over, the plain lock banner
  /// (`inputLock`) stands again.
  public static func lockBanner(_ status: RotationStatus, isInputLocked: Bool) -> PaneAutomationBanner? {
    guard isInputLocked else { return nil }
    if let off = status.automationOff {
      guard off != noHistoryYet else { return nil }
      return PaneAutomationBanner(
        source: .inputLock, text: lockedUntilRestart, detail: PaneAutomationBannerDetail(.inputLockedUntilRestart),
        tone: .problem)
    }
    guard status.phase == .paused || status.phase == .cutover else { return nil }
    guard let wait = status.runWait, wait.step == .cutover else { return inputLock }
    // The ask is the starting banner's, with Cancel (the plain lock offers no button: the same ask offers the same actions).
    return PaneAutomationBanner(
      source: .inputLock, text: wait.description,
      detail: detail(.startingFreshSession(canCancel: true), status, PaneAutomationBannerNumbers(operations: wait.processes)), tone: .info, buttons: [cancel])
  }

  /// The pane's lock banner while a rotation's last step runs (I7): the signals service publishes it when it locks the pane.
  public static let inputLock = PaneAutomationBanner(
    source: .inputLock, text: "Input is locked while this session hands off to a fresh one. Your keys go nowhere until it finishes.",
    detail: PaneAutomationBannerDetail(.inputLock), tone: .info)

  public static let lockedUntilRestart =
    "Input stays locked: the handoff didn't finish. Restart Corc to finish it — your keys go nowhere until then."

  // MARK: Pending

  private static func pending(
    _ status: RotationStatus, facts: RotationBannerFacts, time: (Date) -> String
  ) -> RotationPaneDisplay {
    // First, whatever else is true: a rotation would end the session's teammates, sub-agents or scheduled
    // tasks, so it waits for the owner's Rotate Anyway — also at a full context, and for his own Rotate Now
    // (review-install S1).
    if case .subAgentsRunning(let dependents)? = status.wait {
      // A limit's own handoff waits here too; its banner would sit behind the limit banner (review-hold LOW 3).
      let isLimitMove = status.reason == .usageLimit || status.reason == .usageNear
      let state = RotationBannerState.dependentsRunning(isContextFull: status.isContextFull)
      return shown(
        PaneAutomationBanner(
          source: .rotation, text: dependentsText(dependents, isContextFull: status.isContextFull),
          detail: detail(state, status, PaneAutomationBannerNumbers(dependents: dependents)), tone: .warning,
          buttons: [rotateAnyway, notNow], showsBeforeLimit: isLimitMove))
    }
    if status.isContextFull {
      if let rollback = status.lastRollback, rollback.isUnsentInput {
        return shown(draftInFullSession(rollback, status, facts: facts))
      }
      if let rollback = status.lastRollback, RotationNotices.isFailure(rollback), rollback != .contextFull {
        return shown(contextFullFailed(rollback, status))
      }
      return shown(contextFull(status, facts: facts))
    }
    switch status.wait {
    case .notice(let until):
      return shown(due(status, facts: facts, notice: " (not before \(time(until)))"))
    case .askFirst:
      let text = "\(lead(status, facts: facts)) — a fresh session takes over when you click Rotate Now. \(notCarried(facts))"
      let askFirst = detail(.askFirst, status, PaneAutomationBannerNumbers(percent: leadPercent(status, facts: facts)))
      return shown(banner(text, askFirst, tone: status.isForced ? .warning : .info, buttons: [rotateNow]))
    case .stoppedByYourInput:
      guard let rollback = status.lastRollback, rollback.isUnsentInput else {
        let youTyped = detail(.stoppedByYourInput(.youTyped), status)
        return shown(banner(RotationRollback.youTyped.description, youTyped, tone: .warning, buttons: [tryAgain]))
      }
      let text = status.isLimitBlocked ? atLimit(rollback) : rollback.description
      let state: RotationBannerState =
        status.isLimitBlocked ? .unsentInputAtLimit(rollback) : .stoppedByYourInput(rollback)
      return shown(banner(text, detail(state, status), tone: .warning, buttons: [tryAgain]))
    case .some(let wait) where isRetryHold(wait):
      return shown(retryHold(wait, status: status))
    case .pausedAfterFailures:
      // Only a failed try is "Rotation didn't finish: …": a rollback that is no failure (the session kept working
      // after its handoff) never names the pause (review-rq SHOULD-1).
      if let rollback = status.lastRollback, RotationNotices.isFailure(rollback) {
        return shown(failed(rollback, status))
      }
      return shown(failed(RotationWait.pausedAfterFailures.description, detail(.failed(nil), status)))
    case .heldByOwner, .largeHandoff, .hourlyLimit:
      return RotationPaneDisplay(banner: nil, badge: held(status.wait))
    case .some(let wait):
      let state = RotationBannerState.waiting(RotationWaitKind(wait))
      return shown(banner(wait.description, detail(state, status, PaneAutomationBannerNumbers(wait))))
    case nil:
      return shown(due(status, facts: facts, notice: ""))
    }
  }

  /// The hold after two rollbacks the run retried by itself (`RotationGuards.retryHold`), of any kind: a Codex
  /// goal, turns Claude starts on its own, processes or other work that keeps starting during the handoff. It
  /// holds a session that can't run a turn too (b6's ruling of 2026-10-11; review-proc MUST-1).
  static func isRetryHold(_ wait: RotationWait?) -> Bool {
    switch wait {
    case .goalKeepsWorking?, .backgroundTasksKeepWorking?, .keptWorkingAfterHandoff?, .processesKeepStarting?,
      .cliHelpersKeepRunning?, .dependentsKeepStarting?:
      true
    default: false
    }
  }

  /// That hold's banner, with Try Again and Not Now. A session at its usage limit says so first, and the banner
  /// shows before the limit's own, which has no Try Again (as the sub-agents hold, review-hold LOW 3). A full
  /// context has its own banner (`contextFull`).
  private static func retryHold(_ wait: RotationWait, status: RotationStatus) -> PaneAutomationBanner {
    let isAtLimit = status.isLimitBlocked || status.reason == .usageLimit
    let state = RotationBannerState.retryHold(RotationWaitKind(wait), isAtLimit: isAtLimit)
    return PaneAutomationBanner(
      source: .rotation, text: isAtLimit ? "\(atLimitLead) \(wait.description)" : wait.description,
      detail: detail(state, status, PaneAutomationBannerNumbers(wait)), tone: .warning, buttons: [tryAgain, notNow],
      showsBeforeLimit: isAtLimit)
  }

  /// Why a session at its usage limit can't take input, before a hold's own words.
  static let atLimitLead = "This account hit its usage limit."

  /// "2 teammates and 1 sub-agent still run — rotating ends them." A full context says so first. Provisional
  /// words (Q114).
  static func dependentsText(_ dependents: SessionDependents, isContextFull: Bool) -> String {
    let held = RotationWait.subAgentsRunning(dependents).description
    return isContextFull ? "Context is full. \(held)" : held
  }

  /// The pending (or forced) banner while it may still start.
  private static func due(_ status: RotationStatus, facts: RotationBannerFacts, notice: String) -> PaneAutomationBanner {
    let lead = lead(status, facts: facts)
    let numbers = PaneAutomationBannerNumbers(status.wait, percent: leadPercent(status, facts: facts))
    if status.isForced {
      return banner(
        "\(lead) — rotating at the next pause\(notice). \(notCarried(facts))", detail(.rotatingAtNextPause, status, numbers),
        tone: .warning, buttons: [rotateNow])
    }
    return banner(
      "\(lead) — a fresh session takes over at the next pause\(notice). \(notCarried(facts))",
      detail(.dueAtNextPause, status, numbers), buttons: [rotateNow, notNow])
  }

  /// What a fresh session does not keep, on every banner that says one is coming (Chase's Q119, 2026-10-12;
  /// provisional words). It keeps the model and the permission mode the session has now; a Codex one its effort too.
  static let notCarried = "Claude's /rename name and scheduled tasks don't carry over."
  static let codexNotCarried = "Codex's thread name and any paused goal don't carry over."

  static func notCarried(_ facts: RotationBannerFacts) -> String {
    facts.provider == .codex ? codexNotCarried : notCarried
  }

  /// "Context 72%" or, with no number, why the rotation is due.
  static func lead(_ status: RotationStatus, facts: RotationBannerFacts) -> String {
    switch status.reason {
    case .context?, nil:
      return facts.percent.map { "Context \($0)%" } ?? "This session is nearly full"
    case .tokens?:
      return facts.percent.map { "Context \($0)%" } ?? "This session passed its token cap"
    case .budget?: return "This session has run for a long time"
    case .compaction?: return "\(facts.provider.displayName) compacted this session's context"
    case .usageNear?: return "This account is near its usage limit"
    case .usageLimit?: return "This account hit its usage limit"
    case .owner?: return "You asked for a fresh session"
    case .contextFull?: return "Context is full"
    }
  }

  /// The percent `lead` names: a rotation for the context or its tokens, with a reading. Every other reason's lead
  /// names none — "Context 72%" would be false for a budget rotation.
  static func leadPercent(_ status: RotationStatus, facts: RotationBannerFacts) -> Int? {
    switch status.reason {
    case .context?, .tokens?, nil: facts.percent
    case .budget?, .compaction?, .usageNear?, .usageLimit?, .owner?, .contextFull?: nil
    }
  }

  // MARK: Safe point

  private static func safePoint(_ status: RotationStatus) -> PaneAutomationBanner {
    switch status.wait {
    case .backgroundProcesses(let operations):
      // Never for git alone (lane-mark14 L1): Rotate Anyway passes no git, so a click there did nothing, and the floating ask offered to stop git.
      let canRotateAnyway = operations.allSatisfy { $0.kind == .process } && RotationWait.hasRotateAnyway(operations)
      let numbers = PaneAutomationBannerNumbers(operations: operations)
      return banner(
        backgroundText(operations), detail(.backgroundProcesses(canRotateAnyway: canRotateAnyway), status, numbers),
        buttons: canRotateAnyway ? [rotateAnyway, cancel] : [cancel])
    case .cliHelpersRunning(let helpers):
      // The CLI's own hook that a run went back for (lane-mark4 item 1): named as the CLI's, never as the agent's work. Corc rotates once it ends; Rotate Anyway may end it, never
      // a `git` (lane-mark14 L1): a hold of git alone offers no click.
      let numbers = PaneAutomationBannerNumbers(operations: helpers)
      return banner(
        RotationWait.cliHelpersRunning(helpers).description, detail(.cliHelpersRunning, status, numbers),
        buttons: RotationWait.hasRotateAnyway(helpers) ? [rotateAnyway, cancel] : [cancel])
    case .firstTurn:
      return banner(RotationWait.firstTurn.description, detail(.firstTurn, status), buttons: [cancel])
    default:
      // A run that built its handoff waits for the CLI's own before its launch, and says so (lane-mark7 item 3). A busy pane in the Stop phase says what the rotation waits for
      // before it asks for a handoff, as the run does (lane-mark10 item 8).
      if let wait = status.runWait {
        let numbers = PaneAutomationBannerNumbers(operations: wait.processes)
        let kind: RotationBannerState = wait.step == .handoffRequest ? .awaitingPause : .buildingHandoff
        return banner(wait.description, detail(kind, status, numbers), tone: status.isContextFull ? .warning : .info, buttons: [cancel])
      }
      if status.isContextFull {
        return banner(builtFromTranscript, detail(.buildingHandoff, status), tone: .warning, buttons: [cancel])
      }
      // The session went on after its handoff, which is stale now: the pane says so until the next try (Q121).
      if status.lastRollback == .keptWorkingAfterHandoff {
        return banner(keptWorkingAtSafePoint, detail(.keptWorkingAtSafePoint, status), buttons: [cancel])
      }
      if case .idleHold(let words)? = status.wait { return banner(words, detail(.awaitingPause, status), buttons: [cancel]) }
      return banner("Rotating when the agent pauses.", detail(.awaitingPause, status), buttons: [cancel])
    }
  }

  /// "This session kept working after its handoff. Rotating when the agent pauses." (Chase's Q121, 2026-10-12.)
  static let keptWorkingAtSafePoint = "\(RotationRollback.keptWorkingText) Rotating when the agent pauses."

  /// "Waiting for 1 background process: npm. Rotate Anyway stops it." The names are what Rotate Anyway
  /// will stop (PF13), a job by its own name and not its shell's (`ProtectedOperation.shown`); the git index lock is never stopped, only waited for.
  /// A `git` process holds as git, in git's words, and Rotate Anyway never offers to stop it (lane-mark14 L1, review-mark4 F9): "Waiting for git to finish." alone, or the
  /// others' words with "Rotate Anyway stops it once git ends."
  static func backgroundText(_ operations: [ProtectedOperation]) -> String {
    let shown = ProtectedOperation.shown(operations.filter { $0.kind == .process })
    let processes = shown.filter { !$0.isGit }
    let isGitRunning = processes.count != shown.count
    let lock = operations.contains { $0.kind == .gitIndexLock }
    var parts: [String] = []
    if !processes.isEmpty {
      let count = processes.count == 1 ? "1 background process" : "\(processes.count) background processes"
      let names = processes.map(\.name).joined(separator: ", ")
      parts.append("Waiting for \(count): \(names).")
    }
    if lock { parts.append(processes.isEmpty ? "Waiting for git to finish in this folder." : "Git is busy in this folder.") }
    if isGitRunning, !lock { parts.append(processes.isEmpty ? "Waiting for git to finish." : "Git is busy too.") }
    if !processes.isEmpty, !lock {
      let stops = processes.count == 1 ? "Rotate Anyway stops it" : "Rotate Anyway stops them"
      parts.append(isGitRunning ? "\(stops) once git ends." : "\(stops).")
    }
    return parts.joined(separator: " ")
  }

  // MARK: Running and done

  private static func running(
    _ text: String, _ detail: PaneAutomationBannerDetail, canCancel: Bool
  ) -> PaneAutomationBanner {
    banner(text, detail, buttons: canCancel ? [cancel] : [])
  }

  /// The fresh session starts; Cancel until the cutover.
  private static func startingBanner(_ status: RotationStatus, canCancel: Bool) -> PaneAutomationBanner {
    running(starting, detail(.startingFreshSession(canCancel: canCancel), status), canCancel: canCancel)
  }

  private static func done(_ status: RotationStatus, facts: RotationBannerFacts) -> PaneAutomationBanner {
    let lead = facts.identity ?? status.stoppedNote ?? "Rotated. The fresh session confirmed the handoff."
    // A move's identity leads: what the mark stopped follows it, so the owner still reads it.
    let stopped = facts.identity == nil ? nil : status.stoppedNote
    // Continue still waits on a hook of the fresh session's CLI, and has for 5 minutes: the banner says so, and stays while it does (lane-mark8 item 5).
    let text = [lead, stopped, status.launchNote, status.adoptWarning, status.continueHoldWords].compactMap { $0 }.joined(separator: " ")
    let isHeld = status.continueHoldWords != nil
    // A fresh session that waits for the owner, because Plan mode didn't carry or its handoff said `waiting`, says so until they type: a banner gone in 10 s would leave it idle with no word.
    // A note the owner must find when they come back stays until they dismiss it or the next rotation starts (Chase, 2026-11-05). Dismiss takes Show Handoff's place, so the banner is never
    // taller than a Done's at any width (corc's K). Show Handoff stays in the pane menu.
    let handoff = facts.hasHandoff ? [showHandoff] : []
    let state: RotationBannerState = status.isNoteKept ? .rotatedKeepingNote : facts.identity == nil ? .rotated : .movedToAnotherAccount
    return banner(
      text, detail(state, status),
      tone: status.isWaitingForOwner || isHeld ? .warning : .info,
      buttons: status.isNoteKept ? [dismissDone] : handoff,
      expiresAt: status.isWaitingForOwner || status.isNoteKept || isHeld
        ? nil : (facts.rotatedAt ?? Date()).addingTimeInterval(facts.identity == nil ? doneShows : identityShows))
  }

  // MARK: Context full and rollbacks

  static let builtFromTranscript =
    "Context is full — starting a fresh session from a handoff Corc built from the transcript."
  static let contextFullAsk =
    "Context is full. This session can't take more input — start a fresh session, or run /compact in the pane yourself."

  /// A full context always asks, on every Rotation setting (Chase's Q115, 2026-10-12): Start Fresh Session, or
  /// /compact in the pane. It never says it is starting: nothing starts until the owner clicks
  /// (`builtFromTranscript` shows at the safe point after that click). A hold the owner's own request met
  /// keeps its reason (review-f3 M2).
  private static func contextFull(_ status: RotationStatus, facts: RotationBannerFacts) -> PaneAutomationBanner {
    let handoff = facts.hasHandoff ? [showHandoff] : []
    let hold: String
    let full: PaneAutomationBannerDetail
    switch status.wait {
    case nil, .notice?, .askFirst?, .rotationOff?:
      hold = ""
      full = detail(.contextFull(hold: nil), status)
    case .some(let wait):
      hold = " " + wait.description
      full = detail(.contextFull(hold: RotationWaitKind(wait)), status, PaneAutomationBannerNumbers(wait))
    }
    // The hold after two retried rollbacks keeps its own way out here, beside the full session's: Try Again
    // and Not Now, then Start Fresh Session (review-proc MUST-1).
    let retry = isRetryHold(status.wait) ? [tryAgain, notNow] : []
    return banner(contextFullAsk + hold, full, tone: .warning, buttons: retry + [startFresh] + handoff)
  }

  private static func afterRollback(_ status: RotationStatus, facts: RotationBannerFacts) -> RotationPaneDisplay {
    guard let rollback = status.lastRollback else {
      return status.isContextFull ? shown(contextFull(status, facts: facts)) : .none
    }
    switch rollback {
    case .unsentDraft where status.isContextFull, .unseenEnter where status.isContextFull:
      return shown(draftInFullSession(rollback, status, facts: facts))
    case .unsentDraft where status.isLimitBlocked, .unseenEnter where status.isLimitBlocked:
      let atLimitDetail = detail(.unsentInputAtLimit(rollback), status)
      return shown(banner(atLimit(rollback), atLimitDetail, tone: .warning, buttons: [tryAgain]))
    case .youTyped, .unsentDraft, .unseenEnter:
      let stopped = detail(.stoppedByYourInput(rollback), status)
      return shown(banner(rollback.description, stopped, tone: .warning, buttons: [tryAgain]))
    case .typingTurnedOff, .typingTurnedOffRequestInBox:
      // The owner's own toggle: nothing failed, and Try Again couldn't start anything. The toggle coming back ends it. It goes before the pause banner: a cell shows one, and this one names
      // the toggle too. Behind it the reason showed only as the toggle came back, for 1.2 s (CX8b).
      return shown(
        PaneAutomationBanner(source: .rotation, text: rollback.description, detail: detail(.typingTurnedOff, status), showsBeforePause: true))
    case .cancelled:
      return RotationPaneDisplay(banner: nil, badge: held(.heldByOwner))
    case .heldAtWrite, .turnStartedOnItsOwn, .backgroundTaskTurn, .keptWorkingAfterHandoff:
      // Not the owner's act — a write the verdict held back, or a turn the agent started on its own (a Codex
      // goal, a Claude background task): nobody held the rotation, so nothing shows but what a session with
      // no rollback shows.
      return status.isContextFull ? shown(contextFull(status, facts: facts)) : .none
    case .turnStillRunning, .dependentsStarted:
      // Not the owner's act either: the session's own turn still ran at a built handoff's last look
      // (review-install MUST-1), or a sub-agent started during the run (S1; the pending banner names it).
      // Nothing shows but what a session with no rollback shows.
      return status.isContextFull ? shown(contextFull(status, facts: facts)) : .none
    case .contextFull:
      let handoff = facts.hasHandoff ? [showHandoff] : []
      let full = detail(.contextFull(hold: nil), status)
      return shown(banner(contextFullAsk, full, tone: .warning, buttons: [startFresh] + handoff))
    default:
      return shown(status.isContextFull ? contextFullFailed(rollback, status) : failed(rollback, status))
    }
  }

  /// A draft in a session that can't take input — full, or at its usage limit — can't "keep working"
  /// (review-f3a S1; provisional wording, Chase's call). Only sending it clears the hold: Corc can't
  /// see text deleted or copied away (review-f3a delta S3).
  static let draftInFull = "You have text typed in this session that isn't sent. Send it, then click Start Fresh Session."
  static let draftAtLimit = "You have text typed in this session that isn't sent. Send it, then click Try Again."
  /// An Enter whose prompt Corc never saw go in (a `/` command), in a full session or one at its limit
  /// (lane-cx3 S3; provisional wording, Chase's call).
  static let unseenEnterInFull =
    "You pressed Enter in this session, and Corc couldn't see a prompt go in — a / command, or a completion? Send your next prompt, then click Start Fresh Session."
  static let unseenEnterAtLimit =
    "You pressed Enter in this session, and Corc couldn't see a prompt go in — a / command, or a completion? Send your next prompt, then click Try Again."

  private static func draftInFullSession(
    _ rollback: RotationRollback, _ status: RotationStatus, facts: RotationBannerFacts
  ) -> PaneAutomationBanner {
    let text = rollback == .unseenEnter ? unseenEnterInFull : draftInFull
    return banner(
      text, detail(.unsentInputInFullSession(rollback), status), tone: .warning,
      buttons: [startFresh] + (facts.hasHandoff ? [showHandoff] : []))
  }

  /// What Chase left unsent in a session at its usage limit, which can't "keep working".
  private static func atLimit(_ rollback: RotationRollback) -> String {
    rollback == .unseenEnter ? unseenEnterAtLimit : draftAtLimit
  }

  /// The built handoff's fresh session failed: the dead pane stays, with this banner. A predecessor that
  /// ended is no dead pane: it is gone.
  private static func contextFullFailed(
    _ rollback: RotationRollback, _ status: RotationStatus
  ) -> PaneAutomationBanner {
    guard rollback != .predecessorEnded else { return failed(rollback, status) }
    return banner(
      "Context is full and the fresh session didn't start: \(rollback.description).",
      detail(.contextFullFailed(rollback), status), tone: .problem, buttons: [startFresh, showDetails])
  }

  private static func failed(_ reason: String, _ detail: PaneAutomationBannerDetail) -> PaneAutomationBanner {
    banner(
      "Rotation didn't finish: \(reason). This session keeps working.", detail, tone: .problem,
      buttons: [tryAgain, showDetails])
  }

  /// A predecessor that exited in its handoff turn is gone: no "keeps working", no Try Again (review-f3 B6).
  private static func failed(_ rollback: RotationRollback, _ status: RotationStatus) -> PaneAutomationBanner {
    let failure = detail(.failed(rollback), status)
    guard rollback == .predecessorEnded else { return failed(rollback.description, failure) }
    return banner("Rotation didn't finish: \(rollback.description).", failure, tone: .problem, buttons: [showDetails])
  }

  // MARK: Parts

  private static func held(_ wait: RotationWait?) -> PaneAutomationBadge {
    let words = (wait ?? .heldByOwner).description
    // The plain hold's words are the badge's own: VoiceOver says them once (CX8d).
    return PaneAutomationBadge(
      source: .rotation, text: heldBadgeText, help: words,
      accessibilityLabel: words == RotationWait.heldByOwner.description ? words : "\(heldBadgeText): \(words)")
  }

  private static func shown(_ banner: PaneAutomationBanner) -> RotationPaneDisplay {
    RotationPaneDisplay(banner: banner, badge: nil)
  }

  private static func banner(
    _ text: String, _ detail: PaneAutomationBannerDetail, tone: PaneAutomationBanner.Tone = .info,
    buttons: [AutomationBannerButton] = [], expiresAt: Date? = nil
  ) -> PaneAutomationBanner {
    PaneAutomationBanner(
      source: .rotation, text: text, detail: detail, tone: tone, buttons: buttons, expiresAt: expiresAt)
  }

  /// A rotation banner's detail (step 6 A0): the state its words say, the coordinator's reason as it is — never
  /// the context's by default — and the numbers the words fill in.
  private static func detail(
    _ state: RotationBannerState, _ status: RotationStatus, _ numbers: PaneAutomationBannerNumbers = .none
  ) -> PaneAutomationBannerDetail {
    PaneAutomationBannerDetail(.rotation(state, reason: status.reason), numbers: numbers)
  }

  static let rotateNow = AutomationBannerButton("Rotate Now", action: .rotateNow)
  static let notNow = AutomationBannerButton("Not Now", action: .notNow)
  static let rotateAnyway = AutomationBannerButton("Rotate Anyway", action: .rotateAnyway)
  static let cancel = AutomationBannerButton("Cancel", action: .cancelRotation)
  static let showHandoff = AutomationBannerButton("Show Handoff", action: .showHandoff)
  static let tryAgain = AutomationBannerButton("Try Again", action: .tryAgain)
  static let showDetails = AutomationBannerButton("Show Details", action: .showDetails)
  static let startFresh = AutomationBannerButton("Start Fresh Session", action: .startFreshSession)
  /// A Done banner that keeps a note (`RotationStatus.isNoteKept`): the owner's way to put it away (`RotationCoordinator.dismissDone`).
  static let dismissDone = AutomationBannerButton("Dismiss", action: .dismiss)
}

/// The rotation's notifications (agent-notice category, §4): pending and done only while the pane is not on
/// screen (`PanesOnScreen`, Chase's Q118 of 2026-10-12 — before, done went only while Corc was not frontmost);
/// a failure always. A stop Chase caused (Cancel, his own typing) is no failure.
public enum RotationNotices {
  public struct Notice: Sendable, Equatable {
    public let title: String
    public let body: String
  }

  /// `note`: what the fresh session did not keep (`RotationStatus.launchNote`), after the body (review-rq delta L5).
  public static func done(agentName: String, isOnScreen: Bool, note: String? = nil) -> Notice? {
    guard !isOnScreen else { return nil }
    let body = ["A fresh session took over from the handoff.", note].compactMap { $0 }.joined(separator: " ")
    return Notice(title: "Rotated — \(agentName)", body: body)
  }

  /// One notification per agent (review-rq L5): "Rotated" or "Rotation didn't finish" replaces that agent's
  /// "Rotation pending", and a later pending replaces those — never two of them side by side.
  public static func identifier(agent: String) -> String {
    "rotation-\(agent)"
  }

  /// A rotation became pending (Q118; provisional words): the pane's own banner, word for word. When to send it
  /// is `RotationPendingNotices`'s.
  public static func pending(agentName: String, banner: PaneAutomationBanner) -> Notice {
    Notice(title: "Rotation pending — \(agentName)", body: banner.text)
  }

  public static func failed(_ rollback: RotationRollback, agentName: String) -> Notice? {
    guard isFailure(rollback) else { return nil }
    return Notice(title: "Rotation didn't finish — \(agentName)", body: failedBody(rollback))
  }

  /// Only a session that can still work is said to (review-f3 B6): one that ended is gone, and a full one
  /// takes no input until a fresh session starts.
  static func failedBody(_ rollback: RotationRollback) -> String {
    switch rollback {
    case .predecessorEnded: "\(rollback.description.capitalizingFirst)."
    case .contextFull: "The context is full, so this session can't take more input. Click Start Fresh Session in its pane."
    default: "\(rollback.description.capitalizingFirst). This session keeps working."
    }
  }

  /// review-f5 MF4: a usage move, or any move failover runs (Rotate To another account included), is
  /// failover's to notify — one notification per batch names it (I23) — so the rotation's own Done and
  /// failed notices stay quiet. `reason` is the run's (the status before its Done or its rollback).
  public static func isFailovers(reason: RotationReason?, isFailoverMove: Bool) -> Bool {
    isFailoverMove || reason == .usageLimit || reason == .usageNear
  }

  /// Counts as a failed try (§4 "2 failed tries in a row"): not a Cancel, not Chase's own typing or
  /// unsent draft, not a write the verdict held back.
  public static func isFailure(_ rollback: RotationRollback) -> Bool {
    switch rollback {
    case .cancelled, .youTyped, .unsentDraft, .unseenEnter, .heldAtWrite, .backgroundProcessesStarted, .cliHelpersStillRunning,
      .turnStartedOnItsOwn, .backgroundTaskTurn, .keptWorkingAfterHandoff, .turnStillRunning, .dependentsStarted, .typingTurnedOff, .typingTurnedOffRequestInBox:
      false
    default: true
    }
  }
}

extension String {
  var capitalizingFirst: String {
    guard let first else { return self }
    return first.uppercased() + dropFirst()
  }
}
