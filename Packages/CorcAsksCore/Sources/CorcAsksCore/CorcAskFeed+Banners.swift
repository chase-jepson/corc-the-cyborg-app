import AgentSignalsCore
import Foundation
import OrchestrationCore
import SessionAllocation
import SessionRotation

/// A banner's ask, worded from its detail (step 6 A0), never from its text (R22). The buttons are exactly the
/// banner's own actions, with Corc's verbs: ✓ is the action the words ask for, ✗ the banner's own "no" (Not Now, Do
/// Nothing, Cancel) or else Later or Dismiss; the others follow in the banner's order. A banner with no action of its
/// own offers Show, which focuses the pane.
extension CorcAskFeed {
  static func bannerAsk(_ entry: PaneAutomationBoardEntry, pane: AskPane, timeText: LimitTimeText) -> CorcAsk? {
    let banner = entry.banner
    // A Hand Off the cell shows off is no choice here: the ask says why instead (Chase 11-07), unless the pane's own move
    // is under way (`cantRun`). The others stay offered.
    let handOffWhy = banner.buttons.contains { $0.action == .handOffNow } ? pane.handOffRefusal : nil
    let actions = banner.buttons.map(\.action).filter { handOffWhy == nil || $0 != .handOffNow }
    guard let plan = plan(banner.detail, actions: actions, pane: pane.label, timeText: timeText, handOffWhy: handOffWhy)
    else { return nil }
    // An ask whose whole point is Try Again, on a banner that doesn't offer it (Type into Codex sessions is off, so nothing could start): no "Try again?" (CX8d).
    if plan.yes == [.tryAgain], !actions.contains(.tryAgain) { return nil }
    let route = { (action: AutomationBannerAction) in CorcAskRoute.banner(pane: pane.id, source: banner.source, action: action) }
    let yesAction = plan.yes.first { actions.contains($0) }
    let noAction = actions.first(where: isOwnNo)
    let yesButton = yesAction.map { CorcAskButton(role: .yes, label: plan.label($0), route: route($0)) }
    let noButton = noAction.map { CorcAskButton(role: .no, label: plan.label($0), route: route($0)) }
    let others = actions.filter { $0 != yesAction && $0 != noAction }
      .map { CorcAskButton(role: .other, label: plan.label($0), route: route($0)) }
    return CorcAsk(
      id: bannerID(entry, pane: pane.id), kind: plan.kind, words: plan.words,
      buttons: [yesButton ?? yes(.show, .focusPane(pane.id)), noButton ?? no(plan.fallbackNo, plan.fallbackRoute)]
        + others,
      animation: plan.animation)
  }

  /// The banner's own "no": it holds, takes the banner down or stops what runs, and asks nothing more.
  static func isOwnNo(_ action: AutomationBannerAction) -> Bool {
    switch action {
    case .notNow, .cancelRotation, .dismiss: true
    case .rotateNow, .rotateAnyway, .showHandoff, .tryAgain, .showDetails, .startFreshSession,
      .handOffNow, .showPane, .keepDelivering, .turnOnUsage:
      false
    }
  }

  /// What a banner kind asks: nil for a kind that only says where things stand.
  private static func plan(
    _ detail: PaneAutomationBannerDetail, actions: [AutomationBannerAction], pane: String, timeText: LimitTimeText,
    handOffWhy: String?
  ) -> BannerAskPlan? {
    let numbers = detail.numbers
    switch detail.kind {
    case .rotation(let state, let reason):
      return rotationPlan(state, reason: reason, numbers: numbers, pane: pane)
    case .limit(let account, let window, let next, let handOffTo, let notes):
      return limitPlan(
        LimitAsk(account: account, window: window, next: next, handOffTo: handOffTo, notes: notes), numbers: numbers,
        actions: actions, pane: pane, timeText: timeText, handOffWhy: handOffWhy)
    case .lastTurnFailed:
      return BannerAskPlan(.limit, .lastTurnFailed, ["pane": pane], yes: [])
    case .nearLimit(let account, let window, let handOffTo):
      let values = ["account": account, "window": window.label, "pane": pane, "target": handOffTo]
      // Its Hand Off off: the near-limit fact and why, never "Hand … off now?" (review-handoff F2).
      let words = handOffWhy.map {
        [CorcAskWords.Template.nearLimitHandOffOff.filled(values), cantRun(to: handOffTo, why: $0)].compactMap { $0 }
      }
      return BannerAskPlan(.limit, words: words?.joined(separator: " ") ?? CorcAskWords.Template.nearLimit.filled(values), yes: [.handOffNow]) { action in
        switch action {
        case .handOffNow: CorcAskWords.Label.handOff.filled()
        case .dismiss: CorcAskWords.Label.notNow.filled()
        default: defaultLabel(action)
        }
      }
    case .automationPaused(let pause, _):
      return pausedPlan(pause, pane: pane)
    case .messageLoop:
      let words: CorcAskWords.Template = numbers.count == nil ? .messageLoopUncounted : .messageLoop
      return BannerAskPlan(.messages, words, ["pane": pane, "count": numbers.count.map(String.init) ?? ""], yes: [.keepDelivering])
    case .breaker:
      return BannerAskPlan(.messages, .breaker, ["pane": pane], yes: [], animation: .paneHeld)
    case .inputLockedUntilRestart:
      // The keys go nowhere until Chase restarts Corc (review-f3 M1): it needs him (A1 fix R7).
      return BannerAskPlan(.rotation, .lockedUntilRestart, ["pane": pane], yes: [])
    case .inputLock, .limitContinued, .relaunchToUseVersion:
      return nil
    }
  }

  // MARK: Rotation

  private static func rotationPlan(
    _ state: RotationBannerState, reason: RotationReason?, numbers: PaneAutomationBannerNumbers, pane: String
  ) -> BannerAskPlan? {
    let values = ["pane": pane]
    switch state {
    case .dueAtNextPause, .askFirst:
      return BannerAskPlan(.rotation, dueWords(reason, percent: numbers.percent), values.merging(percent: numbers.percent), yes: [.rotateNow]) {
        $0 == .rotateNow ? CorcAskWords.Label.rotate.filled() : defaultLabel($0)
      }
    case .rotatingAtNextPause:
      return BannerAskPlan(.rotation, .rotationAtNextPause, values, yes: [.rotateNow])
    case .dependentsRunning(let isContextFull):
      let work = numbers.dependents.map(\.listText).flatMap { $0.isEmpty ? nil : $0 }
        ?? CorcAskWords.Template.dependentsUnnamed.filled()
      return BannerAskPlan(
        isContextFull ? .contextFull : .rotation, isContextFull ? .rotationDependentsFull : .rotationDependents,
        ["pane": pane, "work": work], yes: [.rotateAnyway])
    case .backgroundProcesses(let canRotateAnyway):
      guard canRotateAnyway else { return nil }
      // What Rotate Anyway stops: never a `git` (lane-mark14 L1), which still holds after the click.
      let named = numbers.operations.filter { $0.kind == .process && !$0.isGit }.map(\.name)
      // No names, no ask: never "…running: . Rotate anyway and stop them?"
      guard !named.isEmpty else { return nil }
      let words: CorcAskWords.Template = named.count == 1 ? .rotationBackgroundProcess : .rotationBackgroundProcesses
      return BannerAskPlan(.rotation, words, ["pane": pane, "processes": named.joined(separator: ", ")], yes: [.rotateAnyway])
    case .contextFull:
      return BannerAskPlan(.contextFull, .contextFull, values, yes: [.startFreshSession])
    case .contextFullFailed:
      return BannerAskPlan(.contextFull, .contextFullFailed, values, yes: [.startFreshSession])
    case .unsentInputInFullSession(let rollback):
      return BannerAskPlan(
        .contextFull, rollback == .unseenEnter ? .fullUnseenEnter : .fullUnsentDraft, values, yes: [.startFreshSession])
    case .unsentInputAtLimit(let rollback):
      return BannerAskPlan(
        .rotation, rollback == .unseenEnter ? .limitUnseenEnter : .limitUnsentDraft, values, yes: [.tryAgain])
    case .stoppedByYourInput(let rollback):
      let words: CorcAskWords.Template =
        switch rollback {
        case .unsentDraft: .stoppedByUnsentDraft
        case .unseenEnter: .stoppedByUnseenEnter
        default: .stoppedByTyping
        }
      return BannerAskPlan(.rotation, words, values, yes: [.tryAgain])
    case .retryHold(let kind, let isAtLimit):
      guard !isAtLimit else { return BannerAskPlan(.rotation, .retryHoldAtLimit, values, yes: [.tryAgain]) }
      let processes = numbers.operations.filter { $0.kind == .process }.map(\.name).joined(separator: ", ")
      let work = numbers.dependents.map(\.listText).flatMap { $0.isEmpty ? nil : $0 } ?? CorcAskWords.Template.dependentsUnnamed.filled()
      return BannerAskPlan(.rotation, retryWords(kind), ["pane": pane, "processes": processes, "work": work], yes: [.tryAgain])
    case .failed(let rollback):
      guard rollback != .predecessorEnded else {
        return BannerAskPlan(.rotation, .rotationFailedSessionEnded, values, yes: [.showDetails])
      }
      return BannerAskPlan(.rotation, rollback == nil ? .rotationFailedTwice : .rotationFailed, values, yes: [.tryAgain])
    case .automationOff, .waiting, .cliHelpersRunning, .firstTurn, .buildingHandoff, .keptWorkingAtSafePoint, .awaitingPause,
      .writingHandoff, .startingFreshSession, .rotated, .movedToAnotherAccount, .rotatedKeepingNote, .typingTurnedOff, .goalCompactsItself:
      return nil
    }
  }

  /// The retry hold's reason, as its banner says it (lane-mark6 item 8b): one hold never shows two reasons.
  private static func retryWords(_ kind: RotationWaitKind) -> CorcAskWords.Template {
    switch kind {
    case .goalKeepsWorking: .retryHoldGoal
    case .backgroundTasksKeepWorking: .retryHoldBackgroundTasks
    case .keptWorkingAfterHandoff: .retryHoldKeptWorking
    case .processesKeepStarting: .retryHoldProcesses
    case .cliHelpersKeepRunning: .retryHoldCLIOwn
    case .dependentsKeepStarting: .retryHoldWork
    default: .retryHold
    }
  }

  /// Why a rotation is due, as the banner's lead says it (`RotationBanners.lead`): the percent only for a rotation
  /// for the context, with a reading. No reason reads as the context.
  private static func dueWords(_ reason: RotationReason?, percent: Int?) -> CorcAskWords.Template {
    switch reason {
    case .context?, nil: percent == nil ? .rotationDueContext : .rotationDueContextPercent
    case .tokens?: .rotationDueTokens
    case .budget?: .rotationDueBudget
    case .compaction?: .rotationDueCompaction
    case .usageNear?: .rotationDueUsageNear
    case .usageLimit?: .rotationDueUsageLimit
    case .owner?: .rotationDueOwner
    case .contextFull?: .rotationDueContextFull
    }
  }

  // MARK: Automation paused

  /// A changed contract stops Corc's typing until a fix ships (H2): a notice with Show. Every other pause clears by
  /// itself or in Chase's own settings, with nothing to decide here.
  private static func pausedPlan(_ pause: WritePause?, pane: String) -> BannerAskPlan? {
    switch pause {
    case .contractChanged(let provider, _, _)?:
      return BannerAskPlan(
        .changedContract, .contractChanged, ["provider": provider.displayName, "pane": pane], yes: [],
        fallbackNo: .dismiss, animation: .paneHeld)
    case .versionUnknown?, .providerWritesOff?, .selfCheckWaiting?, nil:
      return nil
    }
  }

  // MARK: Parts

  static func defaultLabel(_ action: AutomationBannerAction) -> String {
    let label: CorcAskWords.Label =
      switch action {
      case .rotateNow: .rotateNow
      case .notNow: .notNow
      case .rotateAnyway: .rotateAnyway
      case .cancelRotation: .cancelRotation
      case .showHandoff: .showHandoff
      case .tryAgain: .tryAgain
      case .showDetails: .showDetails
      case .startFreshSession: .startFresh
      case .handOffNow: .handOff
      case .showPane: .showPane
      case .keepDelivering: .keepDelivering
      case .turnOnUsage: .turnOnUsage
      case .dismiss: .dismiss
      }
    return label.filled()
  }
}

extension CorcAskFeed {
  /// "Hand Off to Claude can't run: Open this folder once with Claude first." nil while the pane's own move or rotation is
  /// under way: the banner's rule (`FailoverAvailability.saysWhy`, review-handoff2 M2).
  static func cantRun(to target: String?, why: String) -> String? {
    guard FailoverAvailability.saysWhy(why) else { return nil }
    return CorcAskWords.Template.handOffCantRun.filled(["target": target ?? "another account", "why": FailoverRun.reason(why)])
  }
}

/// What a banner kind asks: the bubble's kind, Corc's words, the actions that answer it in order of preference, the
/// ✗ when the banner has no "no" of its own, the cue, and Corc's label for each action.
struct BannerAskPlan {
  let kind: CorcAskKind
  let words: String
  let yes: [AutomationBannerAction]
  let fallbackNo: CorcAskWords.Label
  let fallbackRoute: CorcAskRoute
  let animation: CorcAskAnimationCue
  let label: (AutomationBannerAction) -> String

  init(
    _ kind: CorcAskKind, _ template: CorcAskWords.Template, _ values: [String: String],
    yes: [AutomationBannerAction], fallbackNo: CorcAskRoute = .later, animation: CorcAskAnimationCue = .newAsk,
    label: @escaping (AutomationBannerAction) -> String = CorcAskFeed.defaultLabel
  ) {
    self.init(kind, words: template.filled(values), yes: yes, fallbackNo: fallbackNo, animation: animation, label: label)
  }

  init(
    _ kind: CorcAskKind, words: String, yes: [AutomationBannerAction], fallbackNo: CorcAskRoute = .later,
    animation: CorcAskAnimationCue = .newAsk,
    label: @escaping (AutomationBannerAction) -> String = CorcAskFeed.defaultLabel
  ) {
    self.kind = kind
    self.words = words
    self.yes = yes
    self.fallbackNo = fallbackNo == .dismiss ? .dismiss : .later
    self.fallbackRoute = fallbackNo == .dismiss ? .dismiss : .later
    self.animation = animation
    self.label = label
  }
}

extension [String: String] {
  fileprivate func merging(percent: Int?) -> [String: String] {
    merging(["percent": percent.map(String.init) ?? ""]) { _, new in new }
  }
}
