import AgentSignalsCore
import Foundation
import SessionAllocation
import SessionRotation
import XCTest
@testable import CorcAsksCore
@testable import OrchestrationCore

/// Step 6 A1 #1 (A4–A11, A6b, A9b): each source fixture maps to §4.4's words, buttons, size and routes.
final class FeedKindsTests: XCTestCase {
  private func ask(_ banner: PaneAutomationBanner?) throws -> CorcAsk {
    try XCTUnwrap(Ask.only(Ask.showing(banner)))
  }

  private func onLimit(_ action: AutomationBannerAction) -> CorcAskRoute { Ask.onBanner(action, source: .limit) }

  // MARK: A4 limit

  func testALimitThatShouldContinueOffersTheBannersHandOffAndDoNothing() throws {
    let limit = try ask(Ask.limit())
    XCTAssertEqual(limit.words, "Claude hit its 5-hour limit in pane \"api\". It should continue at 9:00 AM.")
    XCTAssertEqual(
      limit.buttons,
      [Ask.button(.yes, "Hand off to Codex", onLimit(.handOffNow)), Ask.button(.no, "Do nothing", onLimit(.dismiss))])
    XCTAssertEqual(limit.kind, .limit)
    XCTAssertEqual(limit.animation, .paneHeld, "a usage limit hit: surprised")
    XCTAssertEqual(
      try ask(Ask.limit(.waitAndResume)).buttons,
      [Ask.button(.yes, "Hand off to Codex", onLimit(.handOffNow)), Ask.button(.no, "Later", .later)],
      "Wait and resume offers Hand Off alone")
  }

  /// ⟲ headed-1107d F1, Chase 11-07 ("Say why, in both"): a Hand Off the cell shows off (its target can't start in this
  /// folder) is no choice in the bubble either. The ask still says the limit, then why it can't hand off. Its other
  /// choices stay offered.
  func testALimitAskWithItsHandOffOffSaysWhyAndKeepsItsOtherChoices() throws {
    let why = CodexProjectTrust.notTrustedReason
    var pane = Ask.pane(board: Ask.board([Ask.limit()]))
    pane.handOffRefusal = why
    let limit = try XCTUnwrap(Ask.only(Ask.sources([pane])))
    XCTAssertEqual(
      limit.words,
      "Claude hit its 5-hour limit in pane \"api\". It should continue at 9:00 AM. "
        + "Hand Off to Codex can't run: Open this folder once in Codex first.")
    XCTAssertEqual(limit.buttons, [Ask.button(.yes, "Show", .focusPane(Ask.api)), Ask.button(.no, "Do nothing", onLimit(.dismiss))])
    var withUsage = Ask.pane(board: Ask.board([Ask.limit(isUsageOn: false)]))
    withUsage.handOffRefusal = why
    XCTAssertEqual(
      try XCTUnwrap(Ask.only(Ask.sources([withUsage]))).buttons,
      [Ask.button(.yes, "Turn on usage", onLimit(.turnOnUsage)), Ask.button(.no, "Do nothing", onLimit(.dismiss))])
  }

  /// ⟲ review-handoff F2: the near-limit offer whose Hand Off can't run never asks "Hand pane … off to Codex now?". It
  /// states the near-limit fact and why, with Show and Not now.
  func testANearLimitAskWithItsHandOffOffDoesNotAskForTheHandOff() throws {
    var pane = Ask.pane(board: Ask.board([Ask.nearLimit()]))
    pane.handOffRefusal = CodexProjectTrust.notTrustedReason
    let ask = try XCTUnwrap(Ask.only(Ask.sources([pane])))
    XCTAssertEqual(
      ask.words,
      "Claude is near its 5-hour limit in pane \"api\". Hand Off to Codex can't run: Open this folder once in Codex first.")
    XCTAssertEqual(ask.buttons, [Ask.button(.yes, "Show", .focusPane(Ask.api)), Ask.button(.no, "Not now", onLimit(.dismiss))])
  }

  /// ⟲ review-handoff2 M2: during the owner's own hand-off (the pane's move already asked, or its own rotation running)
  /// the limit ask and the near-limit ask say no can't-run sentence, the banner's rule, and still offer no Hand Off.
  func testAnAskSaysNoCantRunWhileThePanesOwnMoveIsUnderWay() throws {
    for own in [FailoverAvailability.alreadyAsked, RotationAvailability.running] {
      var pane = Ask.pane(board: Ask.board([Ask.limit()]))
      pane.handOffRefusal = own
      let limit = try XCTUnwrap(Ask.only(Ask.sources([pane])))
      XCTAssertEqual(limit.words, "Claude hit its 5-hour limit in pane \"api\". It should continue at 9:00 AM.", own)
      XCTAssertEqual(limit.buttons, [Ask.button(.yes, "Show", .focusPane(Ask.api)), Ask.button(.no, "Do nothing", onLimit(.dismiss))])
      var near = Ask.pane(board: Ask.board([Ask.nearLimit()]))
      near.handOffRefusal = own
      let ask = try XCTUnwrap(Ask.only(Ask.sources([near])))
      XCTAssertEqual(ask.words, "Claude is near its 5-hour limit in pane \"api\".", own)
      XCTAssertEqual(ask.buttons, [Ask.button(.yes, "Show", .focusPane(Ask.api)), Ask.button(.no, "Not now", onLimit(.dismiss))])
    }
  }

  /// ⟲ headed-1107f finding 2: while the first folder check is out, the ask offers no Hand Off and says no can't-run
  /// sentence. Built again once the check answers with no refusal, it offers Hand Off (the bubble re-folds every 2 s).
  func testTheAskOffersHandOffAgainOnceTheFirstCheckAnswers() throws {
    var checking = Ask.pane(board: Ask.board([Ask.limit()]))
    checking.handOffRefusal = FailoverAvailability.checking
    let waiting = try XCTUnwrap(Ask.only(Ask.sources([checking])))
    XCTAssertEqual(waiting.words, "Claude hit its 5-hour limit in pane \"api\". It should continue at 9:00 AM.")
    XCTAssertFalse(waiting.buttons.contains { $0.route == onLimit(.handOffNow) }, "no Hand Off while checking")
    var answered = Ask.pane(board: Ask.board([Ask.limit()]))
    answered.handOffRefusal = nil
    let offered = try XCTUnwrap(Ask.only(Ask.sources([answered])))
    XCTAssertEqual(offered.buttons.first, Ask.button(.yes, "Hand off to Codex", onLimit(.handOffNow)))
  }

  func testALimitWithTurnOnUsageShowsIt() throws {
    let limit = try ask(Ask.limit(.waitAndResume, on: .codexPersonal, hasTarget: false, isUsageOn: false, codexWrites: true))
    XCTAssertEqual(limit.words, "Codex hit its 5-hour limit in pane \"api\". It resumes at 9:00 AM.")
    XCTAssertEqual(
      limit.buttons, [Ask.button(.yes, "Turn on usage", onLimit(.turnOnUsage)), Ask.button(.no, "Later", .later)])
  }

  func testEveryChoiceOfALimitBannerShowsAndThreeMakeALargeBubble() throws {
    let limit = try ask(Ask.limit(isUsageOn: false))
    XCTAssertEqual(
      limit.buttons,
      [
        Ask.button(.yes, "Hand off to Codex", onLimit(.handOffNow)), Ask.button(.no, "Do nothing", onLimit(.dismiss)),
        Ask.button(.other, "Turn on usage", onLimit(.turnOnUsage)),
      ])
    XCTAssertEqual(limit.size, .large)
  }

  func testEachNextStepOfALimitHasItsOwnWords() throws {
    let weekly = try ask(Ask.limit(on: .codexPersonal, window: .weekly, resetsIn: 3 * 86_400))
    XCTAssertEqual(weekly.words, "Codex hit its weekly limit in pane \"api\". The limit resets on Mon Jan 18, 8:00 AM.")
    XCTAssertEqual(weekly.yes?.label, "Hand off to Claude")
    XCTAssertEqual(
      try ask(Ask.limit(window: .unknown, resetsIn: nil)).words,
      "Claude hit its usage limit in pane \"api\". The reset time is unknown.")
    XCTAssertEqual(
      try ask(Ask.limit(window: .modelBucket("opus"))).words,
      "Claude hit its Opus limit in pane \"api\". It should continue at 9:00 AM.")
    XCTAssertEqual(
      try ask(Ask.limit(on: .claudeWork, hasTarget: false, accounts: [.claudePersonal, .claudeWork, .codexPersonal])).words,
      "Claude Work hit its 5-hour limit in pane \"api\". It should continue at 9:00 AM.")
  }

  /// The limit screen and the stale path ask Chase to choose in the pane, whatever buttons they have (A1 fix R4).
  func testTheLimitScreenAndTheStalePathAlwaysAsk() throws {
    let screen = try ask(Ask.limit(.waitAndResume, autoContinue: .knownOff))
    XCTAssertEqual(screen.words, "Claude is waiting at its limit screen in pane \"api\". Choose in the pane.")
    XCTAssertEqual(
      screen.buttons, [Ask.button(.yes, "Hand off to Codex", onLimit(.handOffNow)), Ask.button(.no, "Later", .later)])
    let bare = try ask(Ask.limit(.waitAndResume, hasTarget: false, autoContinue: .knownOff))
    XCTAssertEqual(bare.words, screen.words)
    XCTAssertEqual(bare.buttons, [Ask.button(.yes, "Show", .focusPane(Ask.api)), Ask.button(.no, "Later", .later)])
    let stale = try ask(Ask.limit(path: .stale))
    XCTAssertEqual(stale.words, "Claude did not continue on its own in pane \"api\". Check the pane and choose there.")
    XCTAssertEqual(
      stale.buttons,
      [
        Ask.button(.yes, "Show pane", onLimit(.showPane)), Ask.button(.no, "Later", .later),
        Ask.button(.other, "Hand off to Codex", onLimit(.handOffNow)),
      ])
    let staleBare = try ask(Ask.limit(hasTarget: false, path: .stale))
    XCTAssertEqual(staleBare.buttons, [Ask.button(.yes, "Show pane", onLimit(.showPane)), Ask.button(.no, "Later", .later)])
  }

  /// R22 (A0 F2): never "it should continue" with no word that the handoff failed; once Corc did not type
  /// "continue", never "it resumes".
  func testANoteThatAsksChaseToActIsInTheWords() throws {
    let failed = try ask(Ask.limit(.keepWorking, path: .handOffFailed("Codex is signed out")))
    XCTAssertEqual(
      failed.words, "Claude hit its 5-hour limit in pane \"api\". The handoff did not finish. It should continue at 9:00 AM.")
    XCTAssertEqual(failed.buttons, [Ask.button(.yes, "Show", .focusPane(Ask.api)), Ask.button(.no, "Later", .later)])
    let typed = try ask(
      Ask.limit(.waitAndResume, on: .codexPersonal, codexWrites: true, note: .typedContinueFailed(.notWritten("the pane is busy"))))
    XCTAssertEqual(
      typed.words,
      "Codex hit its 5-hour limit in pane \"api\". I did not type \"continue\" there. Continue in the pane after the reset.")
  }

  /// ⟲ Chase, 2026-11-03, "Hold, one click sends": a pane holding a message because Corc can't tell whether a Codex sub-agent ended asks once, by pane, and
  /// Show opens the Messages list at that message, where Deliver Now is. With nothing to send there is nothing to ask.
  func testAMessageHeldForASubAgentAsksByPane() throws {
    let (pane, first, second) = (UUID(), UUID(), UUID())
    let none = CorcAskFeed.asks(from: Ask.sources([AskPane(id: pane, label: "api")]))
    XCTAssertEqual(none, [])
    let asks = CorcAskFeed.asks(from: Ask.sources([AskPane(id: pane, label: "api", messageHeldForSubAgent: first)]))
    let ask = try XCTUnwrap(asks.first)
    XCTAssertEqual(asks.count, 1)
    XCTAssertEqual(ask.id, .codexSubAgentUnclear(pane: pane))
    XCTAssertEqual(ask.kind, .messages)
    XCTAssertEqual(
      ask.words, "I can't tell whether a Codex sub-agent in pane \"api\" ended, so its messages wait. Deliver Now sends one anyway. Show it?")
    XCTAssertEqual(ask.yes?.route, .openMessages(message: first))
    let next = CorcAskFeed.asks(from: Ask.sources([AskPane(id: pane, label: "api", messageHeldForSubAgent: second)]))
    XCTAssertEqual(next.first?.id, ask.id, "the next message keeps the ask")
  }

  /// CX5, I1: the give-up, the note that says Corc stopped typing, asks the owner to, in Corc's own words. It is not passed over for "It resumes".
  func testANoteThatCorcIsntTypingIsInTheWords() throws {
    // N8, N10: the banner's Hand Off button asks what it asks, whatever the wait says. A screen Corc can't recognize, flapping with a pane hold,
    // and a goal the owner paused change none of its words, so no new ask comes (19 in 100 s, review-cx5).
    let quiet = try ask(Ask.limit(.waitAndResume, on: .codexPersonal, codexWrites: true))
    for note in [LimitPaneNote.screenNotCaptured, .goalPausedByOwner, .waitingForPane(why: "A key went in.")] {
      XCTAssertEqual(try ask(Ask.limit(.waitAndResume, on: .codexPersonal, codexWrites: true, note: note)).words, quiet.words, "\(note)")
    }
    let gaveUp = try ask(Ask.limit(.waitAndResume, on: .codexPersonal, codexWrites: true, note: .continueGaveUp(.continueLine)))
    XCTAssertTrue(gaveUp.words.contains("I stopped waiting to type \"continue\" there. Continue it yourself."), gaveUp.words)
  }

  /// CX5, a goal at its limit: the same asks, naming what Corc would have typed.
  func testAGoalsNotesNameTheGoalsCommand() throws {
    let failed = try ask(Ask.limit(.waitAndResume, on: .codexPersonal, codexWrites: true, note: .typedContinueFailed(.notWritten("busy"), resume: .goalResume)))
    XCTAssertTrue(failed.words.contains("I did not type \"/goal resume\" there. Type it in the pane after the reset."), failed.words)
    let gaveUp = try ask(Ask.limit(.waitAndResume, on: .codexPersonal, codexWrites: true, note: .continueGaveUp(.goalResume)))
    XCTAssertTrue(gaveUp.words.contains("I stopped waiting to type \"/goal resume\" there. Type it yourself."), gaveUp.words)
  }

  /// The bubble keeps one Show Pane ask and never suggests immediate retyping after an uncertain write.
  func testLimitResumeAskDistinguishesNoWriteAndBothUncertainWrites() throws {
    let failures: [(LimitContinueFailure, String)] = [
      (.notWritten("busy"), "I did not type"),
      (.returnWithheld("paste stopped"), "I stopped before sending Return for"),
      (.returnUnconfirmed("turn not seen"), "I could not confirm whether"),
    ]
    for resume in [LimitResume.continueLine, .goalResume] {
      for (failure, lead) in failures {
        let banner = Ask.limit(
          .waitAndResume, on: .codexPersonal, hasTarget: false, codexWrites: true,
          note: .typedContinueFailed(failure, resume: resume))
        let asks = CorcAskFeed.asks(from: Ask.showing(banner))
        XCTAssertEqual(asks.count, 1)
        let result = try XCTUnwrap(asks.first)
        XCTAssertTrue(result.words.contains("\(lead) \"\(resume.typedWords)\""), result.words)
        XCTAssertFalse(result.words.contains("It resumes"), result.words)
        XCTAssertEqual(result.yes?.route, .focusPane(Ask.api))
        switch failure {
        case .notWritten: XCTAssertTrue(result.words.contains("after the reset"), result.words)
        case .returnWithheld:
          XCTAssertTrue(result.words.contains("Check the input box for text I may have left there."), result.words)
          XCTAssertFalse(result.words.contains("Type it"), result.words)
        case .returnUnconfirmed:
          XCTAssertTrue(result.words.contains("before trying again"), result.words)
          XCTAssertFalse(result.words.contains("Type it"), result.words)
        }
      }
    }
  }

  /// CX5, I5: a reset whose time has passed doesn't read as still to come in Corc's words either.
  func testAPastResetReadsAsPast() throws {
    let banner = PaneAutomationBanner(
      source: .limit, text: "Codex 5-hour limit reached. It was due to reset at 9:00 AM.",
      detail: PaneAutomationBannerDetail(
        .limit(account: "Codex", window: .fiveHour, next: .resetPassed, handOffTo: nil, notes: [.continueGaveUp(.continueLine)]),
        numbers: PaneAutomationBannerNumbers(reset: LimitResetTime(Ask.t0, after: Ask.t0.addingTimeInterval(-300)))),
      tone: .warning)
    let passed = try ask(banner)
    XCTAssertTrue(passed.words.hasSuffix("Continue it yourself. It was due to reset at \(Ask.timeText.time(Ask.t0))."), passed.words)
  }

  func testANoteThatOnlyInformsLeavesTheWordsAlone() throws {
    let informed = try ask(Ask.limit(path: .automaticHandOffUnavailable))
    XCTAssertEqual(informed.words, "Claude hit its 5-hour limit in pane \"api\". It should continue at 9:00 AM.")
  }

  /// CT-269: a limit with other accounts and none with room says why in the bubble too, with the banner's own buttons
  /// only (a wait with none offers none).
  func testALimitWithNoRoomElsewhereSaysWhy() throws {
    let sentence = "No other account has room for a Hand Off now."
    let asked = try ask(Ask.limit(.waitAndResume, hasTarget: false, path: .noRoom(sentence)))
    XCTAssertEqual(
      asked.words, "Claude hit its 5-hour limit in pane \"api\". It should continue at 9:00 AM. \(sentence)")
    XCTAssertEqual(asked.kind, .limit)
    XCTAssertFalse(asked.buttons.contains { $0.label.lowercased().contains("hand") }, "\(asked.buttons)")
  }

  /// CT-269 scope: a wait with no target for another reason (Codex writes off) carries no no-room note, and no ask.
  func testALimitWithNoTargetForAnotherReasonStaysQuiet() {
    XCTAssertNil(Ask.only(Ask.showing(Ask.limit(.waitAndResume, hasTarget: false, path: .respond))))
  }

  /// §4.4 has no row for it: flagged in the report.
  func testTheFailedTurnHoldOffersShow() throws {
    let failed = try ask(Ask.lastTurnFailed)
    XCTAssertEqual(failed.words, "The last turn in pane \"api\" ended with an error. Type there to retry. Show it?")
    XCTAssertEqual(failed.buttons, [Ask.button(.yes, "Show", .focusPane(Ask.api)), Ask.button(.no, "Later", .later)])
    XCTAssertEqual(failed.kind, .limit)
  }

  // MARK: A5 near limit

  func testNearALimitOffersHandOffAndTheBannersNotNow() throws {
    let near = try ask(Ask.nearLimit())
    XCTAssertEqual(near.words, "Claude is near its 5-hour limit. Hand pane \"api\" off to Codex now?")
    XCTAssertEqual(
      near.buttons, [Ask.button(.yes, "Hand off", onLimit(.handOffNow)), Ask.button(.no, "Not now", onLimit(.dismiss))])
    XCTAssertEqual(near.kind, .limit)
    XCTAssertEqual(near.animation, .newAsk)
  }

  // MARK: A6 messages, A6b

  func testTheLoopGuardOffersKeepDelivering() throws {
    let loop = try ask(Ask.messageLoop(8))
    XCTAssertEqual(loop.words, "Pane \"api\" got 8 message turns in a row without you. Keep delivering messages?")
    XCTAssertEqual(
      loop.buttons,
      [Ask.button(.yes, "Keep delivering", Ask.onBanner(.keepDelivering, source: .messages)), Ask.button(.no, "Later", .later)])
    XCTAssertEqual(loop.kind, .messages)
  }

  func testTheBreakerOffersShow() throws {
    let breaker = try ask(Ask.breaker)
    XCTAssertEqual(breaker.words, "I could not confirm my last input in pane \"api\". Check it?")
    XCTAssertEqual(breaker.buttons, [Ask.button(.yes, "Show", .focusPane(Ask.api)), Ask.button(.no, "Later", .later)])
    XCTAssertEqual(breaker.animation, .paneHeld, "a pane held: surprised")
  }

  /// ⟲ Chase's Q-C ruling: a failed or expired message whose Send Again can go offers it, with Show beside it.
  func testAMessageThatFailedThisRunOffersSendAgainDismissAndShow() throws {
    for state in [AskFailedMessage.State.failed, .expired] {
      let failed = try XCTUnwrap(Ask.only(failedMessage(state, sendAgain: .offered)), "\(state)")
      XCTAssertEqual(failed.id, .failedMessage(Ask.message))
      XCTAssertEqual(failed.words, "A message to pane \"api\" did not get through. Send it again?")
      XCTAssertEqual(
        failed.buttons,
        [
          Ask.button(.yes, "Send again", .resendMessage(message: Ask.message)), Ask.button(.no, "Dismiss", .dismiss),
          Ask.button(.other, "Show", .openMessages(message: Ask.message)),
        ], "\(state)")
      XCTAssertEqual(failed.size, .large)
      XCTAssertEqual(failed.kind, .messages)
    }
  }

  /// ⟲ A refusal known up front (its pane is gone, messages are off, the queue is full): the ask built before Send
  /// Again, Show only.
  func testAMessageThatCantBeSentAgainNowOffersShowAndDismiss() throws {
    let failed = try XCTUnwrap(Ask.only(failedMessage(.expired, sendAgain: .unavailable)))
    XCTAssertEqual(failed.id, .failedMessage(Ask.message))
    XCTAssertEqual(failed.words, "A message to pane \"api\" did not get through. Show it in Messages?")
    XCTAssertEqual(
      failed.buttons,
      [Ask.button(.yes, "Show", .openMessages(message: Ask.message)), Ask.button(.no, "Dismiss", .dismiss)])
    XCTAssertFalse(failed.buttons.contains { $0.route == .resendMessage(message: Ask.message) })
  }

  /// ⟲ Sent again already: the new message carries on, so the original is no ask.
  func testAMessageSentAgainIsNoAsk() {
    XCTAssertEqual(CorcAskFeed.asks(from: failedMessage(.failed, sendAgain: .sent)), [])
  }

  private func failedMessage(_ state: AskFailedMessage.State, sendAgain: AskFailedMessage.SendAgain) -> AskSources {
    var sources = Ask.sources()
    sources.failedMessages = [
      AskFailedMessage(id: Ask.message, recipientName: "api", state: state, closedThisRun: true, sendAgain: sendAgain)
    ]
    return sources
  }

  /// Not confirmed: Retry is the Messages list's own, for this state only (A1 fix R7).
  func testAMessageThatIsNotConfirmedOffersRetryLaterAndShow() throws {
    var sources = Ask.sources()
    sources.uncertainMessages = [AskUncertainMessage(id: Ask.message, recipientName: "api")]
    let uncertain = try XCTUnwrap(Ask.only(sources))
    XCTAssertEqual(uncertain.id, .uncertainMessage(Ask.message))
    XCTAssertEqual(uncertain.words, "A message to pane \"api\" is not confirmed. Send it again?")
    XCTAssertEqual(
      uncertain.buttons,
      [
        Ask.button(.yes, "Retry", .retryMessage(message: Ask.message)), Ask.button(.no, "Later", .later),
        Ask.button(.other, "Show", .openMessages(message: Ask.message)),
      ])
    XCTAssertEqual(uncertain.size, .large)
    XCTAssertEqual(uncertain.kind, .messages)
  }

  // MARK: The input locked until a restart (A1 fix R7)

  func testAPaneLockedUntilARestartOffersShow() throws {
    let off = RotationStatus(phase: .nominal, automationOff: "The journal can't be read.")
    let locked = try ask(RotationBanners.lockBanner(off, isInputLocked: true))
    XCTAssertEqual(locked.id, .banner(pane: Ask.api, source: .inputLock, occurrence: 1))
    XCTAssertEqual(locked.words, "Pane \"api\" is locked until you restart Corc. Its handoff did not finish. Show it?")
    XCTAssertEqual(locked.buttons, [Ask.button(.yes, "Show", .focusPane(Ask.api)), Ask.button(.no, "Later", .later)])
    XCTAssertEqual(locked.kind, .rotation)
  }

  // MARK: A7 automation paused

  func testAChangedContractIsANoticeWithShowAndDismiss() throws {
    let changed = try ask(Ask.paused(Ask.changed, provider: .claude))
    XCTAssertEqual(
      changed.words,
      "Claude changed something I read in pane \"api\". I stopped typing there until a fix ships. You can still type in it.")
    XCTAssertEqual(changed.buttons, [Ask.button(.yes, "Show", .focusPane(Ask.api)), Ask.button(.no, "Dismiss", .dismiss)])
    XCTAssertEqual(changed.kind, .changedContract)
    XCTAssertEqual(changed.animation, .paneHeld)
  }

  // MARK: A8–A11

  func testAWaitingPaneOffersShow() throws {
    let waiting = try XCTUnwrap(Ask.only(Ask.sources([Ask.pane(Ask.web, "web", waiting: true)])))
    XCTAssertEqual(waiting.id, .waiting(pane: Ask.web))
    XCTAssertEqual(waiting.words, "Pane \"web\" is waiting for you. Show it?")
    XCTAssertEqual(waiting.buttons, [Ask.button(.yes, "Show", .focusPane(Ask.web)), Ask.button(.no, "Later", .later)])
    XCTAssertEqual(waiting.kind, .waiting)
  }

  func testAPlaybookThatNeedsReviewOffersReview() throws {
    var sources = Ask.sources()
    sources.playbooksNeedingReview = [
      AskPlaybook(key: Ask.securitySweep, displayName: "Security sweep"),
      AskPlaybook(key: Ask.securitySweep, displayName: "Security sweep"),
    ]
    let playbook = try XCTUnwrap(Ask.only(sources), "a copy's row shares the listed key: one ask")
    XCTAssertEqual(playbook.id, .playbookReview(Ask.securitySweep))
    XCTAssertEqual(playbook.words, "Playbook \"Security sweep\" changed. Review it?")
    XCTAssertEqual(
      playbook.buttons, [Ask.button(.yes, "Review", .openPlaybook(Ask.securitySweep)), Ask.button(.no, "Later", .later)])
  }

  func testUnreadablePlaybookStateOffersShow() throws {
    var sources = Ask.sources()
    sources.playbookUnreadableState = "The Playbooks state file can't be read: it is damaged"
    let state = try XCTUnwrap(Ask.only(sources))
    XCTAssertEqual(state.id, .playbookState)
    XCTAssertEqual(state.words, "Playbooks can't read their saved state. Move it aside and start fresh?")
    XCTAssertEqual(state.buttons, [Ask.button(.yes, "Show", .openPlaybooksBanner), Ask.button(.no, "Later", .later)])
  }

  func testNotificationsOffOffersOpen() throws {
    var sources = Ask.sources()
    sources.isNotificationsOffNoticeVisible = true
    let off = try XCTUnwrap(Ask.only(sources))
    XCTAssertEqual(off.id, .notificationsOff)
    XCTAssertEqual(off.words, "macOS notifications are off for Corc the Cyborg. Open Settings?")
    XCTAssertEqual(off.buttons, [Ask.button(.yes, "Open", .openNotificationSettings), Ask.button(.no, "Later", .later)])
  }

  func testAFileConflictOffersShow() throws {
    var sources = Ask.sources()
    sources.fileConflicts = [AskFileConflict(tab: Ask.mainSwift)]
    let conflict = try XCTUnwrap(Ask.only(sources))
    XCTAssertEqual(conflict.id, .fileConflict(Ask.mainSwift))
    XCTAssertEqual(conflict.words, "\"main.swift\" changed on disk while you had edits. Show it?")
    XCTAssertEqual(conflict.buttons, [Ask.button(.yes, "Show", .showFile(Ask.mainSwift)), Ask.button(.no, "Later", .later)])
  }

  /// Each ask's words come from the detail: a banner whose text says something else words the same.
  func testTheWordsNeverComeFromTheBannersText() throws {
    let real = try XCTUnwrap(Ask.rotation(Ask.pending(.budget)))
    let lying = PaneAutomationBanner(
      source: real.source, text: "Context 99% — anything at all", detail: real.detail, tone: real.tone,
      buttons: real.buttons)
    XCTAssertEqual(try ask(lying).words, try ask(real).words)
  }
}
