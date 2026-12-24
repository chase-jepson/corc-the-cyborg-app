import AgentSignalsCore
import Foundation
import SessionAllocation
import XCTest
@testable import OrchestrationCore

/// Core-three F4 #2 — a Claude pane at its usage limit (§6, §3.10, A1, A2, fold A, C0b-8). Claude
/// resumes on its own setting; CommandOS shows when, takes the stale path when no resume comes, and
/// never types into the pane or tells the owner to press Enter.
final class LimitWatchClaudeTests: XCTestCase {
  private typealias Harness = LimitWatchHarness

  private func limited(_ configure: (Harness) -> Void = { _ in }) -> Harness {
    let pane = Harness()
    configure(pane)
    pane.ranOneTurn()
    pane.hitsTheLimit()
    return pane
  }

  // MARK: Should continue on its own

  /// ⟲ `StopFailure` + the transcript's reset time → §6's first row, word for word. Usage is off, so
  /// Turn On Usage stands where Hand Off would be (P3-Q5).
  func testAClaudeLimitSaysClaudeShouldContinueOnItsOwn() {
    let pane = limited()
    XCTAssertEqual(pane.banner?.text, "Claude 5-hour limit reached. Claude should continue on its own at 3:10 PM.")
    XCTAssertEqual(pane.banner?.source, .limit)
    XCTAssertEqual(pane.banner?.tone, .warning)
    XCTAssertEqual(pane.banner?.buttons, [AutomationBannerButton("Turn On Usage", action: .turnOnUsage)])
  }

  /// With a target that has room, the button hands off to it (F5 carries it out).
  func testATargetWithRoomIsOfferedAsHandOff() {
    let pane = limited {
      $0.isUsageOn = true
      $0.target = Harness.codexTarget
    }
    XCTAssertEqual(pane.banner?.buttons, [AutomationBannerButton("Hand Off to Codex Now", action: .handOffNow)])
  }

  // MARK: The limit screen

  /// ⟲ A `quota_auto_resume_disabled` notice: Claude waits at its limit screen, which lists paid
  /// options. The owner chooses there; Hand Off is offered; nothing is typed.
  func testTheDisabledNoticeShowsTheLimitScreenWithHandOff() {
    let pane = limited {
      $0.isUsageOn = true
      $0.target = Harness.codexTarget
    }
    pane.advance(by: 1)
    pane.notice(.disabled)
    XCTAssertEqual(pane.banner?.text, "Claude is waiting at its limit screen — choose in the pane.")
    XCTAssertEqual(pane.banner?.tone, .problem)
    XCTAssertEqual(pane.banner?.buttons, [AutomationBannerButton("Hand Off to Codex Now", action: .handOffNow)])
    pane.ticks(for: 30 * 60)
    XCTAssertEqual(pane.banner?.text, "Claude is waiting at its limit screen — choose in the pane.")
    XCTAssertEqual(pane.typedContinues, 0)
  }

  /// A disabled notice with no `StopFailure` before it is a limit too (Claude shows its screen).
  func testADisabledNoticeAloneIsALimit() {
    let pane = Harness()
    pane.ranOneTurn()
    pane.advance(to: Harness.hitAt)
    pane.notice(.disabled)
    XCTAssertEqual(pane.banner?.text, "Claude is waiting at its limit screen — choose in the pane.")
    XCTAssertEqual(pane.limitHits.count, 1)
  }

  // MARK: The stale path

  /// ⟲ No fired notice and no turn within 5 minutes after the reset: "Claude didn't continue on its own
  /// — check the pane and choose there." with Show Pane first. Before that it still says "should".
  func testNoResumeWithinFiveMinutesOfTheResetTakesTheStalePath() {
    let pane = limited()
    pane.tick(at: Harness.resetAt.addingTimeInterval(299))
    XCTAssertEqual(pane.banner?.text, "Claude 5-hour limit reached. Claude should continue on its own at 3:10 PM.")
    pane.tick(at: Harness.resetAt.addingTimeInterval(300))
    XCTAssertEqual(pane.banner?.text, "Claude didn't continue on its own — check the pane and choose there.")
    XCTAssertEqual(pane.banner?.tone, .problem)
    XCTAssertEqual(pane.banner?.buttons.first, AutomationBannerButton("Show Pane", action: .showPane))
    XCTAssertEqual(pane.typedContinues, 0)
  }

  /// ⟲ A stale notice (the Mac slept through the reset): the stale path at the reset, not 5 minutes on.
  func testAStaleNoticeTakesTheStalePathAtTheReset() {
    let pane = limited()
    pane.advance(by: 30)
    pane.notice(.stale)
    XCTAssertEqual(pane.banner?.text, "Claude 5-hour limit reached. Claude should continue on its own at 3:10 PM.")
    pane.tick(at: Harness.resetAt)
    XCTAssertEqual(pane.banner?.text, "Claude didn't continue on its own — check the pane and choose there.")
  }

  /// ⟲ Show Pane focuses the pane — and does nothing else: no typing, no handoff, the banner stays.
  func testShowPaneOnlyFocusesThePane() {
    let pane = limited()
    pane.tick(at: Harness.resetAt.addingTimeInterval(400))
    let before = pane.banner
    pane.click(.showPane)
    XCTAssertEqual(pane.focuses, 1)
    XCTAssertEqual(pane.typedContinues, 0)
    XCTAssertEqual(pane.handOffs, [])
    XCTAssertEqual(pane.banner, before)
    XCTAssertEqual(pane.watch.performing(.showPane), {
      var effects = LimitWatchEffects(banner: .unchanged)
      effects.focusPane = true
      return effects
    }())
  }

  // MARK: Claude continued

  /// ⟲ `quota_auto_resume_fired`: "continued", one notification naming the account and the time, and
  /// no stale path later. The banner goes at the next clean turn end.
  func testClaudesOwnResumeShowsContinuedAndNeverGoesStale() {
    let pane = limited()
    pane.tick(at: Harness.resetAt.addingTimeInterval(60))
    pane.notice(.fired)
    XCTAssertEqual(pane.banner?.text, "Claude continued on its own at 3:11 PM.")
    XCTAssertEqual(pane.banner?.tone, .info)
    let continued = pane.notices.filter { $0.kind == .continued }
    XCTAssertEqual(continued.map(\.title), ["Claude Personal: continued"])
    XCTAssertEqual(continued.map(\.body), ["claude·personal·opus 2 continued on its own at 3:11 PM."])
    pane.ticks(for: 20 * 60)
    XCTAssertEqual(pane.banner?.text, "Claude continued on its own at 3:11 PM.")
    pane.send(.turnEnded(TurnEnd(promptID: "p3")))
    XCTAssertNil(pane.banner)
    XCTAssertEqual(pane.typedContinues, 0)
  }

  /// The owner's own prompt after the limit: no "continued" note or notification — they did it.
  func testTheOwnersOwnPromptClearsTheBannerQuietly() {
    let pane = limited()
    pane.tick(at: Harness.resetAt.addingTimeInterval(30))
    pane.send(.promptSubmitted(promptID: "p3", markers: []), ownerProven: true)
    XCTAssertNil(pane.banner)
    XCTAssertEqual(pane.notices.filter { $0.kind == .continued }, [])
    pane.ticks(for: 10 * 60)
    XCTAssertNil(pane.banner, "no stale path after a resume")
  }

  // MARK: Never typed, never "press Enter"

  /// ⟲ A1, A2: nothing is ever typed into a Claude pane — under every policy, with the Codex flag on,
  /// through the wait, the limit screen, the stale path, Show Pane and Claude's own resume.
  func testNothingIsEverTypedIntoAClaudePane() {
    for policy in LimitPolicy.allCases {
      for notice in [nil, ClaudeAutoResumeNotice.stale, .disabled] {
        let pane = limited {
          $0.policy = policy
          $0.codexWritesEnabled = true
          $0.isUsageOn = true
          $0.target = Harness.codexTarget
        }
        if let notice { pane.notice(notice) }
        pane.ticks(for: 20 * 60)
        pane.click(.showPane)
        pane.ticks(for: 60)
        pane.notice(.fired)
        pane.ticks(for: 60)
        XCTAssertEqual(pane.typedContinues, 0, "\(policy) \(String(describing: notice))")
      }
    }
  }

  /// ⟲ Fold A: no banner and no notification ever tells the owner to press Enter — Enter on Claude's
  /// limit screen can pick a paid option.
  func testNoTextEverTellsTheOwnerToPressEnter() {
    var texts: [String] = []
    for notice in [nil, ClaudeAutoResumeNotice.stale, .disabled, .fired] {
      let pane = limited()
      if let notice { pane.notice(notice) }
      pane.ticks(for: 20 * 60)
      texts += pane.shownBanners.map(\.text) + pane.shownBanners.flatMap { $0.buttons.map(\.title) }
      texts += pane.notices.flatMap { [$0.title, $0.body] }
    }
    let failed = Harness()
    failed.ranOneTurn()
    failed.send(.turnFailed(TurnFailure(error: "overloaded", kind: .other)))
    texts += failed.shownBanners.map(\.text)
    XCTAssertGreaterThan(texts.count, 10)
    for text in texts {
      XCTAssertNil(text.range(of: "enter", options: .caseInsensitive), text)
    }
  }

  // MARK: Notifications and the arbiter

  /// ⟲ One limit-hit notification, sent once the reset time is known, naming the account and the time.
  func testALimitHitNotifiesOnceNamingTheAccountAndTheTime() {
    let pane = limited()
    pane.ticks(for: 10 * 60)
    let hits = pane.notices.filter { $0.kind == .limitHit }
    XCTAssertEqual(hits.map(\.title), ["Claude Personal: 5-hour limit reached"])
    XCTAssertEqual(
      hits.map(\.body), ["claude·personal·opus 2 stopped at 3:05 PM. Claude should continue on its own at 3:10 PM."])
    XCTAssertTrue(hits.first?.id.contains(pane.paneID.uuidString) ?? false)
  }

  /// A limit with no reset time anywhere is notified after `noticeWait`, saying so.
  func testALimitWithNoResetIsNotifiedAfterTheWait() {
    let pane = Harness()
    pane.ranOneTurn()
    pane.hitsTheLimit(window: .unknown, resetsAt: nil)
    XCTAssertEqual(pane.notices, [])
    pane.tick(at: Harness.hitAt.addingTimeInterval(LimitWatchPane.noticeWait))
    XCTAssertEqual(pane.notices.map(\.body), ["claude·personal·opus 2 stopped at 3:05 PM. Resets: unknown."])
    XCTAssertEqual(pane.banner?.text, "Claude usage limit reached. Resets: unknown.")
  }

  /// ⟲ A16, I20: a new limit tells the agent's arbiter once, so a rotation before its input lock rolls
  /// back; a later report of the same limit does not tell it again.
  func testANewLimitTellsTheArbiterOnce() {
    let pane = limited()
    pane.ticks(for: 60)
    XCTAssertEqual(pane.limitHits.count, 1)
    XCTAssertEqual(pane.limitHits.first?.observedAt, Harness.hitAt)
  }

  /// A limit report from before the last clean turn end is about a limit that is over.
  func testAReportOlderThanTheLastCleanTurnEndIsIgnored() {
    let pane = Harness(startAt: Harness.hitAt.addingTimeInterval(60))
    pane.ranOneTurn()
    let old = UsageLimitHit(subscription: .claudePersonal, window: .fiveHour, resetsAt: Harness.resetAt, observedAt: Harness.hitAt)
    let signal = AgentSignal(generation: 1, at: Harness.hitAt, kind: .limitReported(old))
    let step = pane.watch.updating(with: [.signal(signal)], facts: pane.facts)
    XCTAssertNil(step.effects.newLimitHit)
    XCTAssertNil(step.effects.shownBanner)
  }

  // MARK: The status line fills the hit (PF12)

  /// ⟲ `StopFailure` alone names no window or reset; the pane's status line said the 5-hour window was
  /// full until 3:10 PM, so the banner says so (the passive reading, usage off).
  func testTheStatusLineFillsWhatStopFailureLacks() {
    let pane = Harness()
    pane.ranOneTurn()
    pane.statusLine(fiveHourUsed: 100, fiveHourResetsAt: Harness.resetAt)
    pane.hitsTheLimit(window: .unknown, resetsAt: nil)
    XCTAssertEqual(pane.banner?.text, "Claude 5-hour limit reached. Claude should continue on its own at 3:10 PM.")
  }

  /// ⟲ review-f4 B1: a status-line sample whose window reset before the hit is about a window that is
  /// over — it names neither the window nor the reset.
  func testAPastStatusLineWindowIsNotUsed() {
    let pane = Harness()
    pane.ranOneTurn()
    pane.statusLine(fiveHourUsed: 100, fiveHourResetsAt: Harness.hitAt.addingTimeInterval(-600))
    pane.hitsTheLimit(window: .unknown, resetsAt: nil)
    XCTAssertEqual(pane.banner?.text, "Claude usage limit reached. Resets: unknown.")
  }

  /// ⟲ review-f4 B1: the CLI's own window and reset beat what the status line suggested. A 100 % 5-hour
  /// sample filled `StopFailure`'s gaps; the transcript then says the weekly window, until Monday — so
  /// the banner says so, and no stale path sends the owner to the paid-option screen at 3:15.
  func testTheCLIsOwnWindowAndResetBeatTheStatusLine() {
    let pane = Harness()
    pane.ranOneTurn()
    pane.statusLine(fiveHourUsed: 100, fiveHourResetsAt: Harness.resetAt)
    pane.hitsTheLimit(window: .weekly, resetsAt: Harness.weeklyResetAt)
    let weekly = "Claude weekly limit reached. Claude should continue on its own Mon Oct 12, 9:00 AM."
    XCTAssertEqual(pane.banner?.text, weekly)
    pane.ticks(for: 30 * 60)
    XCTAssertEqual(pane.banner?.text, weekly)
  }

  // MARK: Keep working

  /// ⟲ review-f4 B11: Keep working with no failover running (F5 starts with the limit watch, so a running
  /// app never shows this): no handoff started, so the banner never says "handing off" and says it waits.
  func testKeepWorkingWithoutFailoverWaitsAndSaysWhy() {
    let pane = limited {
      $0.policy = .keepWorking
      $0.isUsageOn = true
      $0.target = Harness.codexTarget
    }
    XCTAssertEqual(
      pane.banner?.text,
      "Claude 5-hour limit reached. Claude should continue on its own at 3:10 PM. "
        + "Automatic handoff isn't running, so this session waits.")
    XCTAssertEqual(pane.handOffs, [])
  }

  /// ⟲ Keep working with no account to take the session — this Mac before the Codex check: Codex is its only
  /// other account, and F5's choice leaves it out — waits, and the banner says why. Wait and resume adds
  /// nothing: it waits by choice.
  func testKeepWorkingWithNoAccountToTakeTheSessionSaysWhy() {
    let pane = limited {
      $0.policy = .keepWorking
      $0.isUsageOn = true
      $0.canHandOffAutomatically = true
    }
    XCTAssertEqual(
      pane.banner?.text,
      "Claude 5-hour limit reached. Claude should continue on its own at 3:10 PM. "
        + "No account can take this session now — Codex: can't take a session until Type into Codex sessions is on.")
    XCTAssertEqual(pane.handOffs, [])
    let waiting = limited {
      $0.isUsageOn = true
      $0.canHandOffAutomatically = true
    }
    XCTAssertEqual(waiting.banner?.text, "Claude 5-hour limit reached. Claude should continue on its own at 3:10 PM.")
  }

  /// Keep working with failover wired: one handoff request, with §6's "handing off" banner.
  func testKeepWorkingHandsOffOnce() {
    let pane = limited {
      $0.policy = .keepWorking
      $0.isUsageOn = true
      $0.target = Harness.codexTarget
      $0.canHandOffAutomatically = true
    }
    pane.ticks(for: 60)
    XCTAssertEqual(pane.banner?.text, "Claude 5-hour limit reached — handing off to Codex (gpt-6-sol).")
    XCTAssertEqual(pane.handOffs, [Harness.codexTarget])
  }

  /// A handoff that did not finish falls back to waiting, and the banner says why (§6).
  func testAFailedHandOffFallsBackToWaiting() {
    let pane = limited {
      $0.policy = .keepWorking
      $0.isUsageOn = true
      $0.target = Harness.codexTarget
      $0.canHandOffAutomatically = true
    }
    let failed = pane.watch.notingHandOffFailure("Codex didn't start")
    let step = failed.updating(with: [], facts: pane.facts)
    XCTAssertEqual(
      step.effects.shownBanner?.text,
      "Claude 5-hour limit reached. Claude should continue on its own at 3:10 PM. The handoff didn't finish: Codex didn't start.")
    XCTAssertNil(step.effects.handOff)
  }

  // MARK: Times

  /// Times read as §6 shows them; a 24-hour Mac gets 24-hour times.
  func testTimesReadAsTheBannersShowThem() {
    XCTAssertEqual(Harness.text.time(Harness.resetAt), "3:10 PM")
    XCTAssertEqual(Harness.text.date(Harness.weeklyResetAt), "Mon Oct 12, 9:00 AM")
    let british = LimitTimeText(locale: Locale(identifier: "en_GB"), timeZone: TimeZone(identifier: "America/Mexico_City")!)
    XCTAssertEqual(british.time(Harness.resetAt), "15:10")
  }
}
