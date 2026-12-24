import AgentSignalsCore
import Foundation
import OrchestrationCore
import SessionAllocation

/// A limit banner's kind, by name (`PaneAutomationBannerKind.limit`).
struct LimitAsk {
  /// Display words only (review-a0 default 3): the feed names the account, never branches on it.
  let account: String
  let window: UsageLimitWindow
  let next: LimitBannerNext
  /// Display words only, as `account`.
  let handOffTo: String?
  /// The notes that ask Chase to act (`LimitBannerNote.isAsk`).
  let notes: [LimitBannerNote]
}

extension CorcAskFeed {
  /// A usage limit hit (A4): who hit which limit in which pane, a note that asks Chase to act (R22: never "it should
  /// continue" with no word that the handoff failed), then what happens next; then the banner's own choices. The
  /// limit screen and the stale path always ask: Chase must choose in the pane, with or without a button (A1 fix
  /// R4). Any other limit with no choice and no such note leaves nothing to decide: a handoff under way (Keep
  /// working moves the session itself), or a wait for the reset that offers nothing.
  static func limitPlan(
    _ limit: LimitAsk, numbers: PaneAutomationBannerNumbers, actions: [AutomationBannerAction], pane: String,
    timeText: LimitTimeText, handOffWhy: String? = nil
  ) -> BannerAskPlan? {
    let handOffOff = handOffWhy.flatMap { cantRun(to: limit.handOffTo, why: $0) }.map { [$0] } ?? []
    // CT-269: other accounts exist and none has room: the bubble says why, as the banner does.
    let noRoom = numbers.notes.compactMap(noRoomSentence)
    let why = handOffOff + noRoom
    guard !actions.isEmpty || !limit.notes.isEmpty || choosesInThePane(limit.next) || !why.isEmpty else { return nil }
    return BannerAskPlan(
      .limit, words: ([limitWords(limit, reset: numbers.reset, pane: pane, timeText: timeText)] + why).joined(separator: " "),
      yes: choosesInThePane(limit.next) ? [.showPane, .handOffNow, .turnOnUsage] : [.handOffNow, .turnOnUsage, .showPane],
      animation: .paneHeld
    ) { action in
      switch action {
      case .handOffNow:
        limit.handOffTo.map { CorcAskWords.Label.handOffTo.filled(["target": $0]) } ?? CorcAskWords.Label.handOff.filled()
      case .dismiss: CorcAskWords.Label.doNothing.filled()
      default: defaultLabel(action)
      }
    }
  }

  /// Claude waits at its limit screen, or did not continue on its own: only Chase can choose, in the pane.
  private static func choosesInThePane(_ next: LimitBannerNext) -> Bool {
    switch next {
    case .limitScreen, .didNotContinue: true
    case .handingOff, .shouldContinue, .resumes, .resets, .resetUnknown, .resetPassed: false
    }
  }

  private static func limitWords(
    _ limit: LimitAsk, reset: LimitResetTime?, pane: String, timeText: LimitTimeText
  ) -> String {
    let values = ["account": limit.account, "window": limit.window.label, "pane": pane]
    let notes = limit.notes.compactMap(noteSentence)
    let lead: CorcAskWords.Template =
      switch limit.next {
      case .limitScreen: .limitScreen
      case .didNotContinue: .limitDidNotContinue
      case .handingOff, .shouldContinue, .resumes, .resets, .resetUnknown, .resetPassed: .limitHeadline
      }
    let next = nextSentence(limit, reset: reset.map { resetText($0, timeText: timeText) })
    return ([lead.filled(values)] + notes + next).joined(separator: " ")
  }

  /// What happens next. Once a typed resume failed, Corc never types it for this reset (I14): "It
  /// resumes" would be false, and the note says what to do instead.
  private static func nextSentence(_ limit: LimitAsk, reset: String?) -> [String] {
    let unknown = CorcAskWords.Template.limitResetUnknown.filled()
    func at(_ template: CorcAskWords.Template) -> [String] { [reset.map { template.filled(["reset": $0]) } ?? unknown] }
    switch limit.next {
    case .handingOff(let target, _): return [CorcAskWords.Template.limitHandingOff.filled(["target": target])]
    case .shouldContinue: return at(.limitShouldContinue)
    case .resumes: return limit.notes.contains(where: isTypedContinueFailed) ? [] : at(.limitResumes)
    case .resets: return at(.limitResets)
    case .resetUnknown: return [unknown]
    case .resetPassed: return at(.limitResetPassed)
    case .limitScreen, .didNotContinue: return []
    }
  }

  /// "at 3:10 PM", or "on Mon Oct 12, 9:00 AM" for a reset 12 hours or more away, as the banner decides.
  private static func resetText(_ reset: LimitResetTime, timeText: LimitTimeText) -> String {
    reset.showsDate
      ? CorcAskWords.Template.resetOn.filled(["date": timeText.date(reset.date)])
      : CorcAskWords.Template.resetAt.filled(["time": timeText.time(reset.date)])
  }

  /// A note's sentence; nil for one that only informs, which the kind never carries.
  private static func noteSentence(_ note: LimitBannerNote) -> String? {
    switch note {
    case .handOffFailed: CorcAskWords.Template.limitHandOffFailed.filled()
    case .typedContinueFailed(let failure, let resume):
      switch failure {
      case .notWritten:
        (resume == .goalResume ? CorcAskWords.Template.limitGoalResumeFailed : .limitTypedContinueFailed).filled()
      case .returnWithheld:
        CorcAskWords.Template.limitReturnWithheld.filled(["line": resume.typedWords])
      case .returnUnconfirmed:
        CorcAskWords.Template.limitReturnUnconfirmed.filled(["line": resume.typedWords])
      }
    case .continueGaveUp(let resume):
      (resume == .goalResume ? CorcAskWords.Template.limitGoalResumeGaveUp : .limitContinueGaveUp).filled()
    case .typingContinue, .waitingForPane, .screenNotCaptured, .goalPausedByOwner, .automaticHandOffUnavailable, .noTarget, .noRoom, .automaticMoveRefused: nil
    }
  }

  private static func noRoomSentence(_ note: LimitBannerNote) -> String? {
    if case .noRoom(let why) = note { return why }
    return nil
  }

  private static func isTypedContinueFailed(_ note: LimitBannerNote) -> Bool {
    if case .typedContinueFailed = note { return true }
    return false
  }
}
