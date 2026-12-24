import AgentSignalsCore
import AgentStateCore
import Foundation
import SessionAllocation
import SessionRotation
@testable import OrchestrationCore

/// Every banner the package's builders make, by name (step 6 A0): each rotation state and reason, the limit
/// watch's, failover's near-limit offer, the paused version's and the input lock's. The golden test pins their
/// words; the detail tests read their `detail` from the same list, so no builder branch is left out of either.
enum BannerCatalog {
  static let t0 = Date(timeIntervalSince1970: 1_800_000_000)
  static func clock(_ date: Date) -> String { "+\(Int(date.timeIntervalSince(t0)))s" }
  static let timeText = LimitTimeText(locale: Locale(identifier: "en_US_POSIX"), timeZone: TimeZone(identifier: "UTC")!)

  /// One builder's answer: a banner, a badge, both or neither.
  struct Entry {
    let name: String
    let banner: PaneAutomationBanner?
    let badge: PaneAutomationBadge?
    /// A rotation banner's input, so a test can show the same status with another reason.
    var rotation: (status: RotationStatus, facts: RotationBannerFacts)? = nil
  }

  static var all: [Entry] { rotation + lock + limit + nearLimit + paused }

  // MARK: Rotation

  static let deps = SessionDependents(teammates: 2, subAgents: 1)
  static let npm = ProtectedOperation(kind: .process, name: "npm", pid: 7)
  static let node = ProtectedOperation(kind: .process, name: "node", pid: 8)
  static let lockFile = ProtectedOperation(kind: .gitIndexLock, name: "/private/tmp/x/.git/index.lock")

  static func facts(
    percent: Int? = 72, rotatedAt: Date? = nil, hasHandoff: Bool = false, identity: String? = nil, provider: Provider = .claude
  ) -> RotationBannerFacts {
    RotationBannerFacts(
      percent: percent, mode: .automatic, rotatedAt: rotatedAt, hasHandoff: hasHandoff, identity: identity, provider: provider)
  }

  static func rotation(_ name: String, _ status: RotationStatus, _ facts: RotationBannerFacts = facts()) -> Entry {
    let display = RotationBanners.display(status, facts: facts, time: clock)
    return Entry(name: "rotation." + name, banner: display.banner, badge: display.badge, rotation: (status, facts))
  }

  static var rotation: [Entry] {
    pendingRotation + rotationAtTheSafePoint + runningRotation + rotationAfterARollback
  }

  static var pendingRotation: [Entry] {
    let retryHolds: [(String, RotationWait)] = [
      ("goal", .goalKeepsWorking), ("backgroundTasks", .backgroundTasksKeepWorking),
      ("keptWorking", .keptWorkingAfterHandoff), ("processes", .processesKeepStarting([npm, node])),
      ("dependents", .dependentsKeepStarting(SessionDependents(subAgents: 1))),
    ]
    let otherWaits: [(String, RotationWait)] = [
      ("rotationOff", .rotationOff), ("notAtPrompt", .notAtPrompt("agent is working")), ("firstTurn", .firstTurn),
      ("sessionEnded", .sessionEnded), ("otherAutomation", .otherAutomation(.rotationInProgress)),
      ("backgroundProcesses", .backgroundProcesses([npm])),
    ]
    let reasons: [RotationReason?] = RotationReason.allCases + [nil]
    return [
      rotation("off", RotationStatus(phase: .pending, reason: .context, automationOff: "The journal can't be read.")),
      rotation("offRestart", RotationStatus(phase: .nominal, automationOff: "The handoff didn't finish — restart Corc to finish it.")),
      rotation("offNoHistory", RotationStatus(phase: .nominal, automationOff: RotationBanners.noHistoryYet)),
      rotation("dependents", RotationStatus(phase: .pending, reason: .context, wait: .subAgentsRunning(deps))),
      rotation("dependentsOne", RotationStatus(phase: .pending, reason: .owner, wait: .subAgentsRunning(SessionDependents(scheduledTasks: 1)))),
      rotation(
        "dependentsFullAtLimit",
        RotationStatus(phase: .pending, reason: .usageLimit, wait: .subAgentsRunning(deps), isContextFull: true)),
      rotation("dependentsNearLimit", RotationStatus(phase: .pending, reason: .usageNear, wait: .subAgentsRunning(deps))),
      rotation("fullDraft", RotationStatus(phase: .pending, reason: .contextFull, isContextFull: true, lastRollback: .unsentDraft)),
      rotation(
        "fullEnter", RotationStatus(phase: .pending, reason: .contextFull, isContextFull: true, lastRollback: .unseenEnter),
        facts(hasHandoff: true)),
      rotation("fullFailed", RotationStatus(phase: .pending, reason: .contextFull, isContextFull: true, lastRollback: .noHandoff)),
      rotation(
        "fullPredecessorEnded",
        RotationStatus(phase: .pending, reason: .contextFull, isContextFull: true, lastRollback: .predecessorEnded)),
      rotation(
        "fullAfterFullRollback",
        RotationStatus(phase: .pending, reason: .contextFull, isContextFull: true, lastRollback: .contextFull)),
      rotation("full", RotationStatus(phase: .pending, reason: .contextFull, isContextFull: true)),
      rotation("fullHandoff", RotationStatus(phase: .pending, reason: .contextFull, isContextFull: true), facts(hasHandoff: true)),
      rotation(
        "fullNotice", RotationStatus(phase: .pending, reason: .contextFull, wait: .notice(until: t0), isContextFull: true)),
      rotation("fullHeld", RotationStatus(phase: .pending, reason: .contextFull, wait: .heldByOwner, isContextFull: true)),
      rotation("fullRotationOff", RotationStatus(phase: .pending, reason: .contextFull, wait: .rotationOff, isContextFull: true)),
      rotation(
        "fullRetryHold",
        RotationStatus(phase: .pending, reason: .contextFull, wait: .goalKeepsWorking, isContextFull: true),
        facts(hasHandoff: true)),
      rotation(
        "fullProcessesHold",
        RotationStatus(phase: .pending, reason: .contextFull, wait: .processesKeepStarting([npm]), isContextFull: true)),
      rotation("notice", RotationStatus(phase: .pending, reason: .context, wait: .notice(until: t0.addingTimeInterval(120)))),
      rotation(
        "noticeForced",
        RotationStatus(phase: .pending, reason: .context, isForced: true, wait: .notice(until: t0.addingTimeInterval(60)))),
      rotation("askFirst", RotationStatus(phase: .pending, reason: .context, wait: .askFirst)),
      rotation("askFirstForced", RotationStatus(phase: .pending, reason: .tokens, isForced: true, wait: .askFirst)),
      rotation("askFirstBudget", RotationStatus(phase: .pending, reason: .budget, wait: .askFirst)),
      rotation("youTyped", RotationStatus(phase: .pending, reason: .context, wait: .stoppedByYourInput)),
      rotation(
        "youTypedRollback",
        RotationStatus(phase: .pending, reason: .context, wait: .stoppedByYourInput, lastRollback: .youTyped)),
      rotation(
        "draft", RotationStatus(phase: .pending, reason: .context, wait: .stoppedByYourInput, lastRollback: .unsentDraft)),
      rotation(
        "enter", RotationStatus(phase: .pending, reason: .context, wait: .stoppedByYourInput, lastRollback: .unseenEnter)),
      rotation(
        "draftAtLimit",
        RotationStatus(
          phase: .pending, reason: .context, wait: .stoppedByYourInput, isLimitBlocked: true, lastRollback: .unsentDraft)),
      rotation(
        "enterAtLimit",
        RotationStatus(
          phase: .pending, reason: .context, wait: .stoppedByYourInput, isLimitBlocked: true, lastRollback: .unseenEnter)),
    ]
      + retryHolds.map { rotation("retryHold." + $0.0, RotationStatus(phase: .pending, reason: .context, wait: $0.1)) }
      + [
        rotation(
          "retryHoldLimitBlocked",
          RotationStatus(phase: .pending, reason: .context, wait: .goalKeepsWorking, isLimitBlocked: true)),
        rotation("retryHoldUsageLimit", RotationStatus(phase: .pending, reason: .usageLimit, wait: .backgroundTasksKeepWorking)),
        rotation(
          "pausedAfterFailures",
          RotationStatus(phase: .pending, reason: .context, wait: .pausedAfterFailures, lastRollback: .noHandoff)),
        rotation(
          "pausedAfterFailuresNoFailure",
          RotationStatus(phase: .pending, reason: .context, wait: .pausedAfterFailures, lastRollback: .keptWorkingAfterHandoff)),
        rotation(
          "pausedAfterFailuresEnded",
          RotationStatus(phase: .pending, reason: .context, wait: .pausedAfterFailures, lastRollback: .predecessorEnded)),
        rotation("held", RotationStatus(phase: .pending, reason: .context, wait: .heldByOwner)),
        rotation("largeHandoff", RotationStatus(phase: .pending, reason: .context, wait: .largeHandoff)),
        rotation("hourlyLimit", RotationStatus(phase: .pending, reason: .context, wait: .hourlyLimit)),
      ]
      + otherWaits.map { rotation("wait." + $0.0, RotationStatus(phase: .pending, reason: .context, wait: $0.1)) }
      + reasons.map { rotation("due.\($0?.rawValue ?? "none")", RotationStatus(phase: .pending, reason: $0)) }
      + reasons.map {
        rotation("dueNoPercent.\($0?.rawValue ?? "none")", RotationStatus(phase: .pending, reason: $0), facts(percent: nil))
      }
      + reasons.map {
        rotation("forced.\($0?.rawValue ?? "none")", RotationStatus(phase: .pending, reason: $0, isForced: true))
      }
  }

  static var rotationAtTheSafePoint: [Entry] {
    [
      rotation("safePoint.npm", RotationStatus(phase: .awaitingSafePoint, reason: .context, wait: .backgroundProcesses([npm]))),
      rotation(
        "safePoint.two", RotationStatus(phase: .awaitingSafePoint, reason: .context, wait: .backgroundProcesses([npm, node]))),
      rotation(
        "safePoint.lock", RotationStatus(phase: .awaitingSafePoint, reason: .context, wait: .backgroundProcesses([lockFile]))),
      rotation(
        "safePoint.npmAndLock",
        RotationStatus(phase: .awaitingSafePoint, reason: .context, wait: .backgroundProcesses([npm, lockFile]))),
      // lane-mark4 item 1: the CLI's own hook that a run went back for, and the hold after two such rollbacks.
      rotation("safePoint.cliHelper", RotationStatus(phase: .awaitingSafePoint, reason: .context, wait: .cliHelpersRunning([node]))),
      rotation(
        "safePoint.cliHelpers", RotationStatus(phase: .awaitingSafePoint, reason: .context, wait: .cliHelpersRunning([npm, node]))),
      rotation("cliHelpersHold", RotationStatus(phase: .pending, reason: .context, wait: .cliHelpersKeepRunning([node]))),
      rotation("safePoint.firstTurn", RotationStatus(phase: .awaitingSafePoint, reason: .owner, wait: .firstTurn)),
      rotation(
        "safePoint.full", RotationStatus(phase: .awaitingSafePoint, reason: .contextFull, wait: nil, isContextFull: true)),
      rotation(
        "safePoint.keptWorking",
        RotationStatus(phase: .awaitingSafePoint, reason: .context, lastRollback: .keptWorkingAfterHandoff)),
      rotation("safePoint.pause", RotationStatus(phase: .awaitingSafePoint, reason: .owner, wait: .notAtPrompt("agent is working"))),
      rotation("safePoint.idleHold", RotationStatus(phase: .awaitingSafePoint, reason: .owner, wait: .idleHold(RotationObservationMaker.draftInTheBox))),
      rotation("safePoint.plain", RotationStatus(phase: .awaitingSafePoint, reason: .budget)),
    ]
  }

  static var runningRotation: [Entry] {
    let phases: [RotationPhase] = [.requestingHandoff, .spinningUp, .seeding, .awaitingReady, .paused, .cutover, .retiring]
    return phases.map { rotation("running." + $0.rawValue, RotationStatus(phase: $0, reason: .compaction)) } + [
      // lane-mark7 item 3: the two waits for the CLI's own say what they wait for.
      rotation(
        "running.requestingHandoff.stopPhase",
        RotationStatus(phase: .requestingHandoff, reason: .compaction, runWait: RotationRunWait(step: .handoffRequest, processes: [node]))),
      rotation(
        "running.requestingHandoff.beforeLaunch",
        RotationStatus(phase: .requestingHandoff, reason: .compaction, runWait: RotationRunWait(step: .launch, processes: [node]))),
      rotation(
        "running.builtHandoff.beforeLaunch",
        RotationStatus(phase: .awaitingSafePoint, reason: .contextFull, isContextFull: true, runWait: RotationRunWait(step: .launch, processes: [npm, node]))),
      // lane-mark10 item 8: a busy pane at the safe point in the Stop phase says what the rotation waits for, as the run does.
      rotation(
        "safePoint.stopPhase",
        RotationStatus(
          phase: .awaitingSafePoint, reason: .owner, wait: .notAtPrompt("The session is still printing."),
          runWait: RotationRunWait(step: .handoffRequest, processes: [node]))),
      rotation("rotated", RotationStatus(phase: .rotated, reason: .context), facts(rotatedAt: t0)),
      rotation(
        "rotatedStopped", RotationStatus(phase: .rotated, reason: .context, stoppedNote: "Rotated at 90%. Corc stopped npm."),
        facts(rotatedAt: t0, hasHandoff: true)),
      rotation("rotatedHandoff", RotationStatus(phase: .rotated, reason: .owner), facts(rotatedAt: t0, hasHandoff: true)),
      rotation(
        "rotatedNotes",
        RotationStatus(
          phase: .rotated, reason: .context, adoptWarning: "Its saved entry couldn't be written.",
          launchNote: "Bypass permissions stayed off."),
        facts(rotatedAt: t0)),
      rotation(
        "movedToAccount", RotationStatus(phase: .rotated, reason: .usageLimit),
        facts(rotatedAt: t0, identity: FailoverText.identityBanner(nowOn: "Codex", was: "claude·personal·opus 2", reason: "Claude 5-hour limit"))),
      // lane-mark8 item 5: Continue has waited 5 minutes on a hook of the fresh session's CLI, on the Done banner and after it.
      rotation("rotatedContinueHeld", RotationStatus(phase: .rotated, reason: .context, continueHeldBy: [node]), facts(rotatedAt: t0)),
      rotation("continueHeldAfterDone", RotationStatus(phase: .nominal, continueHeldBy: [node]), facts(rotatedAt: t0)),
    ]
  }

  /// As the coordinator publishes them: a rolled-back status carries no reason (`RotationCoordinator.makeStatus`
  /// with neither a run nor a wait), only the context and limit facts of its last observation (review-a0 LOW-1).
  static var rotationAfterARollback: [Entry] {
    let rollbacks: [(String, RotationRollback)] = [
      ("youTyped", .youTyped), ("draft", .unsentDraft), ("enter", .unseenEnter), ("cancelled", .cancelled),
      ("heldAtWrite", .heldAtWrite("busy")), ("ownTurn", .turnStartedOnItsOwn), ("backgroundTaskTurn", .backgroundTaskTurn),
      ("keptWorking", .keptWorkingAfterHandoff), ("turnStillRunning", .turnStillRunning),
      ("dependentsStarted", .dependentsStarted(deps)), ("contextFull", .contextFull), ("noHandoff", .noHandoff),
      ("predecessorEnded", .predecessorEnded), ("didNotStart", .successorDidNotStart("exit 1")), ("typingTurnedOff", .typingTurnedOff), ("typingTurnedOffRequestInBox", .typingTurnedOffRequestInBox),
      ("processesUnreadable", .processesUnreadable), ("usageLimit", .usageLimit),
    ]
    return [
      rotation("nominal", .nominal),
      rotation("goalCompacts", RotationStatus(phase: .nominal, isGoalCompacting: true)),
      rotation("codexCompaction", RotationStatus(phase: .pending, reason: .compaction), facts(provider: .codex)),
      rotation("codexContext", RotationStatus(phase: .pending, reason: .context, isForced: true), facts(provider: .codex)),
      rotation(
        "codexPlanMode",
        RotationStatus(
          phase: .rotated, launchNote: "Plan mode didn't carry over, so Corc didn't start the work. Set it again with /plan, or tell this session what to do.",
          isWaitingAfterPlanMode: true),
        facts(rotatedAt: t0, provider: .codex)),
      rotation(
        "codexPlanModeAfterRollback",
        RotationStatus(
          phase: .rolledBack, launchNote: "Plan mode didn't carry over, so Corc didn't start the work. Set it again with /plan, or tell this session what to do.",
          isWaitingAfterPlanMode: true),
        facts(provider: .codex)),
      rotation(
        "codexPlanModeNoWorkLeft",
        RotationStatus(
          phase: .rotated, launchNote: "Plan mode didn't carry over. Set it again with /plan, or tell this session what to do.",
          isWaitingAfterPlanMode: true),
        facts(rotatedAt: t0, provider: .codex)),
      rotation(
        "waitingForOwner",
        RotationStatus(
          phase: .rotated, launchNote: "This session is waiting for you, so Corc didn't start the work. Tell it what to do.",
          isWaitingForOwner: true),
        facts(rotatedAt: t0)),
      rotation(
        "waitingForOwnerAfterRollback",
        RotationStatus(
          phase: .rolledBack, launchNote: "This session is waiting for you, so Corc didn't start the work. Tell it what to do.",
          isWaitingForOwner: true),
        facts()),
      rotation("nominalFull", RotationStatus(phase: .nominal, isContextFull: true)),
    ]
      + rollbacks.map { rotation("rolledBack." + $0.0, RotationStatus(phase: .rolledBack, lastRollback: $0.1)) }
      + rollbacks.map {
        rotation(
          "rolledBackFull." + $0.0, RotationStatus(phase: .rolledBack, isContextFull: true, lastRollback: $0.1),
          facts(hasHandoff: true))
      }
      + [
        rotation(
          "rolledBackAtLimit.draft", RotationStatus(phase: .rolledBack, isLimitBlocked: true, lastRollback: .unsentDraft)),
        rotation(
          "rolledBackAtLimit.enter", RotationStatus(phase: .rolledBack, isLimitBlocked: true, lastRollback: .unseenEnter)),
        rotation("nominalAfterFailure", RotationStatus(phase: .nominal, lastRollback: .handoffNotReceived)),
      ]
  }

  static var lock: [Entry] {
    let off = RotationStatus(phase: .nominal, automationOff: "The journal can't be read.")
    return [
      Entry(name: "lock.untilRestart", banner: RotationBanners.lockBanner(off, isInputLocked: true), badge: nil),
      Entry(name: "lock.notLocked", banner: RotationBanners.lockBanner(off, isInputLocked: false), badge: nil),
      Entry(
        name: "lock.noHistory",
        banner: RotationBanners.lockBanner(RotationStatus(phase: .nominal, automationOff: RotationBanners.noHistoryYet), isInputLocked: true),
        badge: nil),
      // lane-mark15 L1c: the switch's wait for the CLI's own, with Cancel; and the plain lock words once it is over.
      Entry(
        name: "lock.atTheSwitch",
        banner: RotationBanners.lockBanner(
          RotationStatus(phase: .paused, runWait: RotationRunWait(step: .cutover, processes: [ProtectedOperation(kind: .process, name: "git", pid: 9)])),
          isInputLocked: true),
        badge: nil),
      Entry(name: "lock.paused", banner: RotationBanners.lockBanner(RotationStatus(phase: .paused), isInputLocked: true), badge: nil),
    ]
  }

  // MARK: Limits

  static let codex = FailoverTarget(subscription: .codexPersonal, name: "Codex", model: "gpt-6-sol", reason: "Codex has room")

  static func limit(
    _ name: String, _ detail: LimitBannerDetail, window: UsageLimitWindow = .fiveHour, subject: String = "Claude",
    buttons: [LimitButton] = [.handOffNow(codex), .doNothing], bannerNote: (words: String, note: LimitBannerNote)? = nil,
    note: LimitPaneNote? = nil
  ) -> Entry {
    let response = LimitResponse(
      action: .askOwner(.owner),
      banner: LimitBanner(subject: subject, window: window, detail: detail, note: bannerNote?.words), buttons: buttons)
    let shown = LimitShown(response, note: bannerNote?.note)
    return Entry(name: "limit." + name, banner: LimitWatchText.banner(shown, text: timeText, note: note), badge: nil)
  }

  static var limit: [Entry] {
    let soon = LimitResetTime(t0.addingTimeInterval(3_600), after: t0)
    let days = LimitResetTime(t0.addingTimeInterval(3 * 86_400), after: t0)
    return [
      limit("handingOff", .handingOff(to: "Codex", model: "gpt-6-sol"), buttons: []),
      limit("shouldContinue", .shouldContinue(soon)),
      limit("shouldContinueWork", .shouldContinue(soon), subject: "Claude Work", buttons: [.doNothing]),
      limit("limitScreen", .limitScreen, buttons: [.showPane]),
      limit("didNotContinue", .didNotContinue, buttons: [.showPane, .doNothing]),
      limit("resumes", .resumes(soon), subject: "Codex", buttons: [.turnOnUsage, .doNothing]),
      limit("resetsWeekly", .resets(days), window: .weekly, subject: "Codex"),
      limit("resetsOpus", .resets(soon), window: .modelBucket("opus")),
      limit("resetUnknown", .resetUnknown, window: .unknown),
      limit(
        "bannerNote", .resets(soon),
        bannerNote: (LimitWatchText.automaticHandOffUnavailable, .automaticHandOffUnavailable)),
      limit("typingNote", .resumes(soon), subject: "Codex", note: .typingContinue(.continueLine)),
      limit("typedFailedNote", .resumes(soon), subject: "Codex", note: .typedContinueFailed(.notWritten("the pane is busy"))),
      limit("typedReturnWithheldNote", .resumes(soon), subject: "Codex", note: .typedContinueFailed(.returnWithheld("the paste stopped"))),
      limit("typedReturnUnconfirmedNote", .resumes(soon), subject: "Codex", note: .typedContinueFailed(.returnUnconfirmed("the turn did not appear"))),
      limit("resetPassed", .resetPassed(days), window: .weekly, subject: "Codex"),
      limit("screenNotCapturedNote", .resetPassed(days), window: .weekly, subject: "Codex", note: .screenNotCaptured),
      limit("continueGaveUpNote", .resetPassed(days), window: .weekly, subject: "Codex", note: .continueGaveUp(.continueLine)),
      limit("goalTypingNote", .resetPassed(days), window: .weekly, subject: "Codex", note: .typingContinue(.goalResume)),
      limit("goalWaitingNote", .resetPassed(days), window: .weekly, subject: "Codex", note: .waitingForPane(why: "the pane is busy", resume: .goalResume)),
      limit("goalFailedNote", .resetPassed(days), window: .weekly, subject: "Codex", note: .typedContinueFailed(.notWritten("the pane is busy"), resume: .goalResume)),
      limit("goalReturnWithheldNote", .resetPassed(days), window: .weekly, subject: "Codex", note: .typedContinueFailed(.returnWithheld("the paste stopped"), resume: .goalResume)),
      limit("goalReturnUnconfirmedNote", .resetPassed(days), window: .weekly, subject: "Codex", note: .typedContinueFailed(.returnUnconfirmed("the turn did not appear"), resume: .goalResume)),
      limit("goalGaveUpNote", .resetPassed(days), window: .weekly, subject: "Codex", note: .continueGaveUp(.goalResume)),
      Entry(name: "limit.lastTurnFailed", banner: LimitWatchText.lastTurnFailedBanner(), badge: nil),
      Entry(
        name: "limit.continuedOnItsOwn",
        banner: LimitWatchText.continuedBanner(subject: "Claude", at: t0, onItsOwn: true, text: timeText), badge: nil),
      Entry(
        name: "limit.continued",
        banner: LimitWatchText.continuedBanner(subject: "Codex Work", at: t0, onItsOwn: false, text: timeText), badge: nil),
    ]
  }

  // MARK: Near a limit

  static func offer(_ session: Subscription, fiveHour: Double, weekly: Double = 0.2) -> PreemptiveOffer? {
    let evaluation = PreemptiveHandoffRule(mode: .offer).evaluate(
      session: session, sessionModel: "opus", quota: FailoverFixtures.quota(session, fiveHour: fiveHour, weekly: weekly),
      isUsageOn: true, isLimitBlocked: false, target: FailoverTargetChoice(target: codex, assessments: []),
      automaticMove: .allowed, accounts: [.claudePersonal, .claudeWork, .codexPersonal], history: PreemptiveHistory(),
      now: t0)
    guard case .offer(let offer) = evaluation.verdict else { return nil }
    return offer
  }

  static var nearLimit: [Entry] {
    [
      Entry(name: "nearLimit.fiveHour", banner: offer(.claudePersonal, fiveHour: 0.91).map(FailoverText.nearLimitBanner), badge: nil),
      Entry(
        name: "nearLimit.weekly", banner: offer(.claudeWork, fiveHour: 0.1, weekly: 0.96).map(FailoverText.nearLimitBanner),
        badge: nil),
    ]
  }

  // MARK: Paused version

  static func paused(_ name: String, _ pause: WritePause?, needsRelaunch: Bool = false, hooksOff: String? = nil, provider: Provider = .codex) -> Entry {
    let notice = pause.flatMap { PausedVersionNotice(.paused($0), provider: provider) }
    return Entry(
      name: "paused." + name, banner: PausedVersionBanner.banner(notice: notice, needsRelaunch: needsRelaunch, hooksOff: hooksOff),
      badge: nil)
  }

  static let hooksOff = "Claude's hooks are off in your settings, so automation is off here."

  static var paused: [Entry] {
    let changed = WritePause.contractChanged(.claude, version: "2.1.311", findings: ["Claude's Stop hook data has no prompt_id."])
    return [
      paused("contractChanged", changed, provider: .claude),
      paused("contractChangedNoVersion", .contractChanged(.claude, version: nil, findings: []), provider: .claude),
      paused("versionUnknown", .versionUnknown(.claude), provider: .claude),
      paused("providerWritesOff", .providerWritesOff(.codex)),
      paused("hooksOff", nil, hooksOff: hooksOff, provider: .claude),
      paused("hooksOffAndChanged", changed, hooksOff: hooksOff, provider: .claude),
      paused("relaunch", nil, needsRelaunch: true),
      paused("relaunchWithHooksOff", nil, needsRelaunch: true, hooksOff: hooksOff, provider: .claude),
      paused("nothing", nil),
    ]
  }
}
