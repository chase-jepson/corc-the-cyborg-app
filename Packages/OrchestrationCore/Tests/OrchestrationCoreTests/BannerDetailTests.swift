import AgentSignalsCore
import Foundation
import SessionAllocation
import SessionRotation
import XCTest
@testable import OrchestrationCore

/// ⟲ Step 6 A0: every banner the package's builders make carries the detail its builder meant — the kind (for a
/// rotation, its state AND its reason) and the numbers its words fill in. Corc's bubble words each ask from this
/// alone, so a builder branch with a wrong or missing detail is a bubble that lies.
final class BannerDetailTests: XCTestCase {
  private typealias Kind = PaneAutomationBannerKind
  private typealias Numbers = PaneAutomationBannerNumbers
  private typealias C = BannerCatalog

  private static func rotation(_ state: RotationBannerState, _ reason: RotationReason?) -> Kind {
    .rotation(state, reason: reason)
  }

  /// Each banner's kind, by its catalog name. The test fails for a catalog banner missing here, so a new builder
  /// branch needs its detail stated.
  private static let kinds: [String: Kind] = {
    var kinds: [String: Kind] = [
      "rotation.off": rotation(.automationOff, .context),
      "rotation.offRestart": rotation(.automationOff, nil),
      "rotation.dependents": rotation(.dependentsRunning(isContextFull: false), .context),
      "rotation.dependentsOne": rotation(.dependentsRunning(isContextFull: false), .owner),
      "rotation.dependentsFullAtLimit": rotation(.dependentsRunning(isContextFull: true), .usageLimit),
      "rotation.dependentsNearLimit": rotation(.dependentsRunning(isContextFull: false), .usageNear),
      "rotation.fullDraft": rotation(.unsentInputInFullSession(.unsentDraft), .contextFull),
      "rotation.fullEnter": rotation(.unsentInputInFullSession(.unseenEnter), .contextFull),
      "rotation.fullFailed": rotation(.contextFullFailed(.noHandoff), .contextFull),
      "rotation.fullPredecessorEnded": rotation(.failed(.predecessorEnded), .contextFull),
      "rotation.fullAfterFullRollback": rotation(.contextFull(hold: nil), .contextFull),
      "rotation.full": rotation(.contextFull(hold: nil), .contextFull),
      "rotation.fullHandoff": rotation(.contextFull(hold: nil), .contextFull),
      "rotation.fullNotice": rotation(.contextFull(hold: nil), .contextFull),
      "rotation.fullHeld": rotation(.contextFull(hold: .heldByOwner), .contextFull),
      "rotation.fullRotationOff": rotation(.contextFull(hold: nil), .contextFull),
      "rotation.fullRetryHold": rotation(.contextFull(hold: .goalKeepsWorking), .contextFull),
      "rotation.fullProcessesHold": rotation(.contextFull(hold: .processesKeepStarting), .contextFull),
      "rotation.notice": rotation(.dueAtNextPause, .context),
      "rotation.noticeForced": rotation(.rotatingAtNextPause, .context),
      "rotation.askFirst": rotation(.askFirst, .context),
      "rotation.askFirstForced": rotation(.askFirst, .tokens),
      "rotation.askFirstBudget": rotation(.askFirst, .budget),
      "rotation.youTyped": rotation(.stoppedByYourInput(.youTyped), .context),
      "rotation.youTypedRollback": rotation(.stoppedByYourInput(.youTyped), .context),
      "rotation.draft": rotation(.stoppedByYourInput(.unsentDraft), .context),
      "rotation.enter": rotation(.stoppedByYourInput(.unseenEnter), .context),
      "rotation.draftAtLimit": rotation(.unsentInputAtLimit(.unsentDraft), .context),
      "rotation.enterAtLimit": rotation(.unsentInputAtLimit(.unseenEnter), .context),
      "rotation.retryHold.goal": rotation(.retryHold(.goalKeepsWorking, isAtLimit: false), .context),
      "rotation.retryHold.backgroundTasks": rotation(.retryHold(.backgroundTasksKeepWorking, isAtLimit: false), .context),
      "rotation.retryHold.keptWorking": rotation(.retryHold(.keptWorkingAfterHandoff, isAtLimit: false), .context),
      "rotation.retryHold.processes": rotation(.retryHold(.processesKeepStarting, isAtLimit: false), .context),
      "rotation.retryHold.dependents": rotation(.retryHold(.dependentsKeepStarting, isAtLimit: false), .context),
      "rotation.retryHoldLimitBlocked": rotation(.retryHold(.goalKeepsWorking, isAtLimit: true), .context),
      "rotation.retryHoldUsageLimit": rotation(.retryHold(.backgroundTasksKeepWorking, isAtLimit: true), .usageLimit),
      "rotation.pausedAfterFailures": rotation(.failed(.noHandoff), .context),
      "rotation.pausedAfterFailuresNoFailure": rotation(.failed(nil), .context),
      "rotation.pausedAfterFailuresEnded": rotation(.failed(.predecessorEnded), .context),
      "rotation.wait.rotationOff": rotation(.waiting(.rotationOff), .context),
      "rotation.wait.notAtPrompt": rotation(.waiting(.notAtPrompt), .context),
      "rotation.wait.firstTurn": rotation(.waiting(.firstTurn), .context),
      "rotation.wait.sessionEnded": rotation(.waiting(.sessionEnded), .context),
      "rotation.wait.otherAutomation": rotation(.waiting(.otherAutomation(.rotationInProgress)), .context),
      "rotation.wait.backgroundProcesses": rotation(.waiting(.backgroundProcesses), .context),
      "rotation.safePoint.npm": rotation(.backgroundProcesses(canRotateAnyway: true), .context),
      "rotation.safePoint.two": rotation(.backgroundProcesses(canRotateAnyway: true), .context),
      "rotation.safePoint.lock": rotation(.backgroundProcesses(canRotateAnyway: false), .context),
      "rotation.safePoint.npmAndLock": rotation(.backgroundProcesses(canRotateAnyway: false), .context),
      "rotation.safePoint.cliHelper": rotation(.cliHelpersRunning, .context),
      "rotation.safePoint.cliHelpers": rotation(.cliHelpersRunning, .context),
      "rotation.cliHelpersHold": rotation(.retryHold(.cliHelpersKeepRunning, isAtLimit: false), .context),
      "rotation.safePoint.firstTurn": rotation(.firstTurn, .owner),
      "rotation.safePoint.full": rotation(.buildingHandoff, .contextFull),
      "rotation.safePoint.keptWorking": rotation(.keptWorkingAtSafePoint, .context),
      "rotation.safePoint.pause": rotation(.awaitingPause, .owner),
      "rotation.safePoint.idleHold": rotation(.awaitingPause, .owner),
      "rotation.safePoint.plain": rotation(.awaitingPause, .budget),
      "rotation.running.requestingHandoff": rotation(.writingHandoff, .compaction),
      "rotation.running.requestingHandoff.stopPhase": rotation(.writingHandoff, .compaction),
      "rotation.running.requestingHandoff.beforeLaunch": rotation(.writingHandoff, .compaction),
      "rotation.running.builtHandoff.beforeLaunch": rotation(.buildingHandoff, .contextFull),
      "rotation.safePoint.stopPhase": rotation(.awaitingPause, .owner),
      "rotation.running.cutover": rotation(.startingFreshSession(canCancel: false), .compaction),
      "rotation.running.retiring": rotation(.startingFreshSession(canCancel: false), .compaction),
      "rotation.rotated": rotation(.rotated, .context),
      "rotation.rotatedStopped": rotation(.rotatedKeepingNote, .context),
      "rotation.rotatedHandoff": rotation(.rotated, .owner),
      "rotation.rotatedNotes": rotation(.rotated, .context),
      "rotation.movedToAccount": rotation(.movedToAnotherAccount, .usageLimit),
      "rotation.rotatedContinueHeld": rotation(.rotated, .context),
      "rotation.continueHeldAfterDone": rotation(.rotated, nil),
      "rotation.nominalFull": rotation(.contextFull(hold: nil), nil),
      "rotation.goalCompacts": rotation(.goalCompactsItself, nil),
      "rotation.codexCompaction": rotation(.dueAtNextPause, .compaction),
      "rotation.codexContext": rotation(.rotatingAtNextPause, .context),
      "rotation.codexPlanMode": rotation(.rotated, nil),
      "rotation.codexPlanModeAfterRollback": rotation(.rotated, nil),
      "rotation.codexPlanModeNoWorkLeft": rotation(.rotated, nil),
      "rotation.waitingForOwner": rotation(.rotated, nil),
      "rotation.waitingForOwnerAfterRollback": rotation(.rotated, nil),
      "rotation.rolledBackAtLimit.draft": rotation(.unsentInputAtLimit(.unsentDraft), nil),
      "rotation.rolledBackAtLimit.enter": rotation(.unsentInputAtLimit(.unseenEnter), nil),
      "rotation.nominalAfterFailure": rotation(.failed(.handoffNotReceived), nil),
      "lock.untilRestart": .inputLockedUntilRestart,
      "lock.atTheSwitch": rotation(.startingFreshSession(canCancel: true), nil),
      "lock.paused": .inputLock,
      "limit.handingOff": .limit(
        account: "Claude", window: .fiveHour, next: .handingOff(to: "Codex", model: "gpt-6-sol"), handOffTo: nil),
      "limit.shouldContinue": .limit(account: "Claude", window: .fiveHour, next: .shouldContinue, handOffTo: "Codex"),
      "limit.shouldContinueWork": .limit(account: "Claude Work", window: .fiveHour, next: .shouldContinue, handOffTo: nil),
      "limit.limitScreen": .limit(account: "Claude", window: .fiveHour, next: .limitScreen, handOffTo: nil),
      "limit.didNotContinue": .limit(account: "Claude", window: .fiveHour, next: .didNotContinue, handOffTo: nil),
      "limit.resumes": .limit(account: "Codex", window: .fiveHour, next: .resumes, handOffTo: nil),
      "limit.resetsWeekly": .limit(account: "Codex", window: .weekly, next: .resets, handOffTo: "Codex"),
      "limit.resetsOpus": .limit(account: "Claude", window: .modelBucket("opus"), next: .resets, handOffTo: "Codex"),
      "limit.resetUnknown": .limit(account: "Claude", window: .unknown, next: .resetUnknown, handOffTo: "Codex"),
      "limit.bannerNote": .limit(account: "Claude", window: .fiveHour, next: .resets, handOffTo: "Codex"),
      "limit.typingNote": .limit(account: "Codex", window: .fiveHour, next: .resumes, handOffTo: "Codex"),
      "limit.typedFailedNote": .limit(
        account: "Codex", window: .fiveHour, next: .resumes, handOffTo: "Codex",
        notes: [.typedContinueFailed(.notWritten("the pane is busy"))]),
      "limit.typedReturnWithheldNote": .limit(
        account: "Codex", window: .fiveHour, next: .resumes, handOffTo: "Codex",
        notes: [.typedContinueFailed(.returnWithheld("the paste stopped"))]),
      "limit.typedReturnUnconfirmedNote": .limit(
        account: "Codex", window: .fiveHour, next: .resumes, handOffTo: "Codex",
        notes: [.typedContinueFailed(.returnUnconfirmed("the turn did not appear"))]),
      "limit.resetPassed": .limit(account: "Codex", window: .weekly, next: .resetPassed, handOffTo: "Codex"),
      "limit.screenNotCapturedNote": .limit(account: "Codex", window: .weekly, next: .resetPassed, handOffTo: "Codex"),
      "limit.continueGaveUpNote": .limit(account: "Codex", window: .weekly, next: .resetPassed, handOffTo: "Codex", notes: [.continueGaveUp(.continueLine)]),
      "limit.goalTypingNote": .limit(account: "Codex", window: .weekly, next: .resetPassed, handOffTo: "Codex"),
      "limit.goalWaitingNote": .limit(account: "Codex", window: .weekly, next: .resetPassed, handOffTo: "Codex"),
      "limit.goalFailedNote": .limit(
        account: "Codex", window: .weekly, next: .resetPassed, handOffTo: "Codex", notes: [.typedContinueFailed(.notWritten("the pane is busy"), resume: .goalResume)]),
      "limit.goalReturnWithheldNote": .limit(
        account: "Codex", window: .weekly, next: .resetPassed, handOffTo: "Codex", notes: [.typedContinueFailed(.returnWithheld("the paste stopped"), resume: .goalResume)]),
      "limit.goalReturnUnconfirmedNote": .limit(
        account: "Codex", window: .weekly, next: .resetPassed, handOffTo: "Codex", notes: [.typedContinueFailed(.returnUnconfirmed("the turn did not appear"), resume: .goalResume)]),
      "limit.goalGaveUpNote": .limit(account: "Codex", window: .weekly, next: .resetPassed, handOffTo: "Codex", notes: [.continueGaveUp(.goalResume)]),
      "limit.lastTurnFailed": .lastTurnFailed,
      "limit.continuedOnItsOwn": .limitContinued(account: "Claude", onItsOwn: true),
      "limit.continued": .limitContinued(account: "Codex Work", onItsOwn: false),
      "nearLimit.fiveHour": .nearLimit(account: "Claude Personal", window: .fiveHour, handOffTo: "Codex"),
      "nearLimit.weekly": .nearLimit(account: "Claude Work", window: .weekly, handOffTo: "Codex"),
      "paused.contractChanged": .automationPaused(changed, isHooksOff: false),
      "paused.contractChangedNoVersion": .automationPaused(
        .contractChanged(.claude, version: nil, findings: []), isHooksOff: false),
      "paused.versionUnknown": .automationPaused(.versionUnknown(.claude), isHooksOff: false),
      "paused.providerWritesOff": .automationPaused(.providerWritesOff(.codex), isHooksOff: false),
      "paused.hooksOff": .automationPaused(nil, isHooksOff: true),
      "paused.hooksOffAndChanged": .automationPaused(changed, isHooksOff: true),
      "paused.relaunch": .relaunchToUseVersion,
      "paused.relaunchWithHooksOff": .automationPaused(nil, isHooksOff: true),
    ]
    for phase in ["spinningUp", "seeding", "awaitingReady", "paused"] {
      kinds["rotation.running." + phase] = rotation(.startingFreshSession(canCancel: true), .compaction)
    }
    for reason in RotationReason.allCases + [nil] {
      let name = reason?.rawValue ?? "none"
      kinds["rotation.due." + name] = rotation(.dueAtNextPause, reason)
      kinds["rotation.dueNoPercent." + name] = rotation(.dueAtNextPause, reason)
      kinds["rotation.forced." + name] = rotation(.rotatingAtNextPause, reason)
    }
    let failures: [(String, RotationRollback)] = [
      ("noHandoff", .noHandoff), ("didNotStart", .successorDidNotStart("exit 1")),
      ("processesUnreadable", .processesUnreadable), ("usageLimit", .usageLimit),
    ]
    for (name, rollback) in failures {
      kinds["rotation.rolledBack." + name] = rotation(.failed(rollback), nil)
      kinds["rotation.rolledBackFull." + name] = rotation(.contextFullFailed(rollback), nil)
    }
    kinds["rotation.rolledBack.predecessorEnded"] = rotation(.failed(.predecessorEnded), nil)
    kinds["rotation.rolledBackFull.predecessorEnded"] = rotation(.failed(.predecessorEnded), nil)
    for (name, rollback) in [("youTyped", RotationRollback.youTyped), ("draft", .unsentDraft), ("enter", .unseenEnter)] {
      kinds["rotation.rolledBack." + name] = rotation(.stoppedByYourInput(rollback), nil)
    }
    kinds["rotation.rolledBackFull.youTyped"] = rotation(.stoppedByYourInput(.youTyped), nil)
    kinds["rotation.rolledBackFull.draft"] = rotation(.unsentInputInFullSession(.unsentDraft), nil)
    kinds["rotation.rolledBackFull.enter"] = rotation(.unsentInputInFullSession(.unseenEnter), nil)
    kinds["rotation.rolledBack.contextFull"] = rotation(.contextFull(hold: nil), nil)
    kinds["rotation.rolledBack.typingTurnedOff"] = rotation(.typingTurnedOff, nil)
    kinds["rotation.rolledBackFull.typingTurnedOff"] = rotation(.typingTurnedOff, nil)
    kinds["rotation.rolledBack.typingTurnedOffRequestInBox"] = rotation(.typingTurnedOff, nil)
    kinds["rotation.rolledBackFull.typingTurnedOffRequestInBox"] = rotation(.typingTurnedOff, nil)
    for name in ["heldAtWrite", "ownTurn", "backgroundTaskTurn", "keptWorking", "turnStillRunning", "dependentsStarted", "contextFull"] {
      kinds["rotation.rolledBackFull." + name] = rotation(.contextFull(hold: nil), nil)
    }
    return kinds
  }()

  private static let changed = WritePause.contractChanged(
    .claude, version: "2.1.311", findings: ["Claude's Stop hook data has no prompt_id."])

  /// The numbers of each banner whose words fill some in; every other banner carries none.
  private static let numbers: [String: Numbers] = {
    let soon = LimitResetTime(C.t0.addingTimeInterval(3_600), after: C.t0)
    let npm = ProtectedOperation(kind: .process, name: "npm")
    let node = ProtectedOperation(kind: .process, name: "node")
    var numbers: [String: Numbers] = [
      "rotation.dependents": Numbers(dependents: C.deps),
      "rotation.dependentsOne": Numbers(dependents: SessionDependents(scheduledTasks: 1)),
      "rotation.dependentsFullAtLimit": Numbers(dependents: C.deps),
      "rotation.dependentsNearLimit": Numbers(dependents: C.deps),
      "rotation.fullProcessesHold": Numbers(operations: [npm]),
      "rotation.notice": Numbers(percent: 72, at: C.t0.addingTimeInterval(120)),
      "rotation.codexContext": Numbers(percent: 72),
      "rotation.noticeForced": Numbers(percent: 72, at: C.t0.addingTimeInterval(60)),
      "rotation.askFirst": Numbers(percent: 72),
      "rotation.askFirstForced": Numbers(percent: 72),
      "rotation.retryHold.processes": Numbers(operations: [npm, node]),
      "rotation.retryHold.dependents": Numbers(dependents: SessionDependents(subAgents: 1)),
      "rotation.wait.backgroundProcesses": Numbers(operations: [npm]),
      // lane-mark15 L1c: the switch's wait names what it waits for.
      "lock.atTheSwitch": Numbers(operations: [ProtectedOperation(kind: .process, name: "git", pid: 9)]),
      "rotation.safePoint.npm": Numbers(operations: [npm]),
      "rotation.safePoint.two": Numbers(operations: [npm, node]),
      "rotation.safePoint.lock": Numbers(operations: [C.lockFile]),
      "rotation.safePoint.npmAndLock": Numbers(operations: [npm, C.lockFile]),
      "rotation.safePoint.cliHelper": Numbers(operations: [node]),
      "rotation.safePoint.cliHelpers": Numbers(operations: [npm, node]),
      "rotation.cliHelpersHold": Numbers(operations: [node]),
      "rotation.running.requestingHandoff.stopPhase": Numbers(operations: [node]),
      "rotation.running.requestingHandoff.beforeLaunch": Numbers(operations: [node]),
      "rotation.running.builtHandoff.beforeLaunch": Numbers(operations: [npm, node]),
      "rotation.safePoint.stopPhase": Numbers(operations: [node]),
      "limit.shouldContinue": Numbers(reset: soon),
      "limit.shouldContinueWork": Numbers(reset: soon),
      "limit.resumes": Numbers(reset: soon),
      "limit.resetsWeekly": Numbers(reset: LimitResetTime(C.t0.addingTimeInterval(3 * 86_400), after: C.t0)),
      "limit.resetsOpus": Numbers(reset: soon),
      "limit.bannerNote": Numbers(reset: soon, notes: [.automaticHandOffUnavailable]),
      "limit.typingNote": Numbers(reset: soon, notes: [.typingContinue(.continueLine)]),
      "limit.typedFailedNote": Numbers(reset: soon),
      "limit.typedReturnWithheldNote": Numbers(reset: soon),
      "limit.typedReturnUnconfirmedNote": Numbers(reset: soon),
      "limit.resetPassed": Numbers(reset: LimitResetTime(C.t0.addingTimeInterval(3 * 86_400), after: C.t0)),
      "limit.goalTypingNote": Numbers(reset: LimitResetTime(C.t0.addingTimeInterval(3 * 86_400), after: C.t0), notes: [.typingContinue(.goalResume)]),
      "limit.goalWaitingNote": Numbers(reset: LimitResetTime(C.t0.addingTimeInterval(3 * 86_400), after: C.t0), notes: [.waitingForPane(why: "the pane is busy", resume: .goalResume)]),
      "limit.goalFailedNote": Numbers(reset: LimitResetTime(C.t0.addingTimeInterval(3 * 86_400), after: C.t0)),
      "limit.goalReturnWithheldNote": Numbers(reset: LimitResetTime(C.t0.addingTimeInterval(3 * 86_400), after: C.t0)),
      "limit.goalReturnUnconfirmedNote": Numbers(reset: LimitResetTime(C.t0.addingTimeInterval(3 * 86_400), after: C.t0)),
      "limit.goalGaveUpNote": Numbers(reset: LimitResetTime(C.t0.addingTimeInterval(3 * 86_400), after: C.t0)),
      "limit.screenNotCapturedNote": Numbers(reset: LimitResetTime(C.t0.addingTimeInterval(3 * 86_400), after: C.t0), notes: [.screenNotCaptured]),
      "limit.continueGaveUpNote": Numbers(reset: LimitResetTime(C.t0.addingTimeInterval(3 * 86_400), after: C.t0)),
      "limit.continuedOnItsOwn": Numbers(at: C.t0),
      "limit.continued": Numbers(at: C.t0),
      "nearLimit.fiveHour": Numbers(percent: 91),
      "nearLimit.weekly": Numbers(percent: 96),
    ]
    for reason in [RotationReason.context, .tokens] {
      numbers["rotation.due." + reason.rawValue] = Numbers(percent: 72)
      numbers["rotation.forced." + reason.rawValue] = Numbers(percent: 72)
    }
    numbers["rotation.due.none"] = Numbers(percent: 72)
    numbers["rotation.forced.none"] = Numbers(percent: 72)
    return numbers
  }()

  /// ⟲ Every catalog banner's kind and numbers are the ones its builder meant, and no banner goes without one.
  func testEveryBannerCarriesTheDetailItsBuilderMeant() throws {
    let shown = C.all.filter { $0.banner != nil }
    XCTAssertGreaterThan(shown.count, 140)
    for entry in shown {
      let detail = try XCTUnwrap(entry.banner?.detail)
      guard let kind = Self.kinds[entry.name] else {
        XCTFail("\(entry.name): no kind stated for \(detail.kind)")
        continue
      }
      XCTAssertEqual(detail.kind, kind, entry.name)
      XCTAssertEqual(detail.numbers, Self.numbers[entry.name] ?? .none, entry.name)
    }
    let named = Set(shown.map(\.name))
    XCTAssertEqual(Set(Self.kinds.keys).subtracting(named), [], "kinds stated for banners the catalog no longer makes")
    XCTAssertEqual(Set(Self.numbers.keys).subtracting(named), [], "numbers stated for banners the catalog no longer makes")
  }

  /// ⟲ The reason is the coordinator's, never the context's by default: a budget rotation says budget and names no
  /// percent, though its pane has a reading — "almost full (72%)" would be false for it.
  func testABudgetRotationIsNeverTheContextKind() throws {
    let budget = try XCTUnwrap(
      RotationBanners.display(RotationStatus(phase: .pending, reason: .budget), facts: C.facts(percent: 72), time: C.clock).banner)
    let context = try XCTUnwrap(
      RotationBanners.display(RotationStatus(phase: .pending, reason: .context), facts: C.facts(percent: 72), time: C.clock).banner)

    XCTAssertEqual(budget.detail.kind, .rotation(.dueAtNextPause, reason: .budget))
    XCTAssertNil(budget.detail.numbers.percent)
    XCTAssertEqual(context.detail.kind, .rotation(.dueAtNextPause, reason: .context))
    XCTAssertEqual(context.detail.numbers.percent, 72)
  }

  /// A process the scan sees again is the same news: the numbers keep its name, never its process id.
  func testTheNumbersKeepNoProcessID() {
    let numbers = Numbers(operations: [ProtectedOperation(kind: .process, name: "npm", pid: 7)])
    XCTAssertEqual(numbers, Numbers(operations: [ProtectedOperation(kind: .process, name: "npm", pid: 8)]))
    XCTAssertNil(numbers.operations.first?.pid)
  }

  /// The wait's own kind for every `RotationWait`, its numbers aside.
  func testEveryWaitHasItsKind() {
    let waits: [(RotationWait, RotationWaitKind)] = [
      (.notice(until: C.t0), .notice), (.heldByOwner, .heldByOwner), (.askFirst, .askFirst), (.rotationOff, .rotationOff),
      (.largeHandoff, .largeHandoff), (.hourlyLimit, .hourlyLimit), (.pausedAfterFailures, .pausedAfterFailures),
      (.stoppedByYourInput, .stoppedByYourInput), (.goalKeepsWorking, .goalKeepsWorking),
      (.backgroundTasksKeepWorking, .backgroundTasksKeepWorking), (.keptWorkingAfterHandoff, .keptWorkingAfterHandoff),
      (.processesKeepStarting([C.npm]), .processesKeepStarting), (.dependentsKeepStarting(C.deps), .dependentsKeepStarting),
      (.subAgentsRunning(C.deps), .subAgentsRunning), (.notAtPrompt("x"), .notAtPrompt), (.idleHold("x"), .idleHold),
      (.backgroundProcesses([C.npm]), .backgroundProcesses), (.firstTurn, .firstTurn), (.sessionEnded, .sessionEnded),
      (.cliHelpersRunning([C.npm]), .cliHelpersRunning), (.cliHelpersKeepRunning([C.npm]), .cliHelpersKeepRunning),
      (.otherAutomation(.rotationFinishing), .otherAutomation(.rotationFinishing)),
    ]
    for (wait, kind) in waits {
      XCTAssertEqual(RotationWaitKind(wait), kind, "\(wait)")
    }
  }
}
