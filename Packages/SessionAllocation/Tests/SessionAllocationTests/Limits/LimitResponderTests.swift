import XCTest
@testable import SessionAllocation

/// Plan S4 #1: the §6 table as a decision table, with the cautious defaults (PF1: wait and resume plus
/// a Hand Off button) and gate A1 (no decision plans a write into the blocked pane; a move at a limit
/// uses a CommandOS-built handoff), A2 (Claude "should continue on its own"), fold A and A15. Who resumes
/// is derived from the hit's provider and the capabilities, never passed in (review F1/F2).
final class LimitResponderTests: XCTestCase {
  private typealias F = LimitFixtures
  private let reset = F.t0 + 3_600

  private func situation(
    target: FailoverTarget? = F.target(), capabilities: ResumeCapabilities = ResumeCapabilities(),
    notice: ClaudeAutoResumeNotice? = nil, isUsageOn: Bool = true, automaticMove: MoveAllowance = .allowed,
    accounts: [Subscription] = F.twoAccounts
  ) -> LimitSituation {
    LimitSituation(
      accounts: accounts, target: F.choice(target), capabilities: capabilities, lastClaudeNotice: notice,
      isUsageOn: isUsageOn, automaticMove: automaticMove)
  }

  /// Every kind of session: Claude armed, Claude known off, Claude after a disabled notice, Codex before
  /// and after C0b.
  private var sessions: [(hit: UsageLimitHit, capabilities: ResumeCapabilities, notice: ClaudeAutoResumeNotice?)] {
    [
      (F.hit(), ResumeCapabilities(), nil),
      (F.hit(), ResumeCapabilities(claudeAutoContinue: .knownOff), nil),
      (F.hit(), F.codexTyping, .disabled),
      (F.hit(.codexPersonal), ResumeCapabilities(), nil),
      (F.hit(.codexPersonal), F.codexTyping, nil),
    ]
  }

  private func respond(
    _ policy: LimitPolicy, hit: UsageLimitHit = F.hit(), _ situation: LimitSituation
  ) -> LimitResponse {
    LimitResponder(policy: policy).respond(to: hit, in: situation)
  }

  private func text(_ response: LimitResponse) -> String {
    response.banner.text(formatTime: F.timeText, formatDate: F.dateText)
  }

  /// ⟲ PF1: the default policy waits; it never moves a session on its own.
  func testTheDefaultPolicyIsWaitAndResume() {
    XCTAssertEqual(LimitResponder().policy, .waitAndResume)
    XCTAssertEqual(LimitDefaults.policy, .waitAndResume)
  }

  /// ⟲ A1: across every policy, kind of session, target and usage state, a decision is never a write
  /// into the blocked pane, and a move at a limit always uses a CommandOS-built handoff.
  func testNoDecisionWritesIntoTheBlockedPane() {
    for policy in LimitPolicy.allCases {
      for session in sessions {
        for target in [F.target(), nil] {
          for isUsageOn in [true, false] {
            let situation = situation(
              target: target, capabilities: session.capabilities, notice: session.notice, isUsageOn: isUsageOn)
            if case .handOff(_, let handoff) = respond(policy, hit: session.hit, situation).action {
              XCTAssertEqual(handoff, .commandOSBuilt, "\(policy)")
            }
          }
        }
      }
    }
  }

  // MARK: Wait and resume (the default)

  /// ⟲ Claude: its own auto-continue should resume it; CommandOS types nothing. A target with room is a
  /// button, never taken on its own.
  func testWaitAndResumeLeavesClaudeToItsOwnAutoContinue() {
    let response = respond(.waitAndResume, situation())
    XCTAssertEqual(response.action, .waitForReset(.claudeAutoContinue))
    XCTAssertEqual(text(response), "Claude 5-hour limit reached. Claude should continue on its own at T+3600.")
    XCTAssertEqual(response.buttons, [.handOffNow(F.target())])
    XCTAssertEqual(response.buttons.first?.title, "Hand Off to Codex Now")
  }

  /// Codex before C0b: banner only, with the reset date when it is days away.
  func testCodexBeforeC0bIsBannerOnly() {
    let weekly = F.hit(.codexPersonal, window: .weekly, resetsAt: F.t0 + 3 * 86_400)
    let response = respond(.waitAndResume, hit: weekly, situation(target: nil))
    XCTAssertEqual(response.action, .waitForReset(.owner))
    XCTAssertEqual(text(response), "Codex weekly limit reached. Resets D+259200.")
    XCTAssertEqual(response.buttons, [])
  }

  /// Codex after C0b: Corc resumes it after the reset.
  func testCodexAfterC0bResumes() {
    let response = respond(
      .waitAndResume, hit: F.hit(.codexPersonal), situation(target: nil, capabilities: F.codexTyping))
    XCTAssertEqual(response.action, .waitForReset(.typedContinue))
    XCTAssertEqual(text(response), "Codex 5-hour limit reached. Resumes at T+3600.")
  }

  /// No reset time: banner only.
  func testAnUnknownResetIsBannerOnly() {
    let response = respond(.waitAndResume, hit: F.hit(resetsAt: nil), situation(target: nil))
    XCTAssertEqual(text(response), "Claude 5-hour limit reached. Resets: unknown.")
    XCTAssertEqual(response.buttons, [])
  }

  /// ⟲ P3-Q5: with usage off there is no target, and Turn On Usage stands where Hand Off would be.
  func testUsageOffOffersTurnOnUsage() {
    let response = respond(.waitAndResume, situation(target: nil, isUsageOn: false))
    XCTAssertEqual(response.buttons, [.turnOnUsage])
    XCTAssertEqual(response.buttons.first?.title, "Turn On Usage")
  }

  /// Other windows name themselves: weekly, a model's own bucket.
  func testTheBannerNamesTheWindow() {
    let opus = respond(.waitAndResume, hit: F.hit(window: .modelBucket("opus")), situation(target: nil))
    XCTAssertEqual(text(opus), "Claude Opus limit reached. Claude should continue on its own at T+3600.")
  }

  // MARK: Keep working

  /// ⟲ Keep working + a target with room: hand off now, with a CommandOS-built handoff (A1).
  func testKeepWorkingHandsOffToATargetWithRoom() {
    let response = respond(.keepWorking, situation())
    XCTAssertEqual(response.action, .handOff(F.target(), .commandOSBuilt))
    XCTAssertEqual(text(response), "Claude 5-hour limit reached — handing off to Codex (gpt-6-sol).")
    XCTAssertEqual(response.buttons, [])
  }

  /// ⟲ Keep working, but `MoveBudget` holds automatic moves: wait, offer the button, say why.
  func testKeepWorkingWaitsWhenTheMoveBudgetIsSpent() {
    let response = respond(.keepWorking, situation(automaticMove: .refused(.dailyBound(used: 2, limit: 2))))
    XCTAssertEqual(response.action, .waitForReset(.claudeAutoContinue))
    XCTAssertEqual(response.buttons, [.handOffNow(F.target())])
    XCTAssertEqual(
      text(response),
      "Claude 5-hour limit reached. Claude should continue on its own at T+3600. "
        + "This session already moved 2 of 2 times today, so it waits.")
  }

  /// Keep working with no target: wait for the reset.
  func testKeepWorkingWithNoTargetWaits() {
    let response = respond(.keepWorking, situation(target: nil))
    XCTAssertEqual(response.action, .waitForReset(.claudeAutoContinue))
    XCTAssertEqual(response.buttons, [])
  }

  // MARK: Ask me

  /// ⟲ Ask me starts nothing: Hand Off to Codex Now · Do Nothing. It only adds buttons — Claude's own
  /// setting still decides whether it continues, and the action carries that owner so the resume is
  /// still followed (review F2).
  func testAskMeStartsNothing() {
    let response = respond(.ask, situation())
    XCTAssertEqual(response.action, .askOwner(.claudeAutoContinue))
    XCTAssertEqual(response.buttons, [.handOffNow(F.target()), .doNothing])
    XCTAssertEqual(response.buttons.map(\.title), ["Hand Off to Codex Now", "Do Nothing"])
    XCTAssertEqual(text(response), "Claude 5-hour limit reached. Claude should continue on its own at T+3600.")
  }

  /// ⟲ corc3 (F2): under Ask me a Codex session is never typed into, even after C0b — banner "Resets at".
  func testAskMeNeverTypesIntoCodex() {
    let codex = respond(.ask, hit: F.hit(.codexPersonal), situation(target: nil, capabilities: F.codexTyping))
    XCTAssertEqual(codex.action, .askOwner(.owner))
    XCTAssertEqual(text(codex), "Codex 5-hour limit reached. Resets at T+3600.")
    XCTAssertEqual(codex.buttons, [.doNothing])
  }

  // MARK: After a failed handoff

  /// A handoff that did not finish falls back to waiting, says why, and offers no second try.
  func testAFailedHandoffFallsBackToWaiting() {
    let response = LimitResponder(policy: .keepWorking).fallBack(
      to: F.hit(), in: situation(), handoffFailure: "the fresh session didn't start")
    XCTAssertEqual(response.action, .waitForReset(.claudeAutoContinue))
    XCTAssertEqual(response.buttons, [])
    XCTAssertEqual(
      text(response),
      "Claude 5-hour limit reached. Claude should continue on its own at T+3600. "
        + "The handoff didn't finish: the fresh session didn't start.")
  }

  /// Two Claude accounts on this Mac: the banner names the workspace.
  func testTheBannerNamesTheWorkspaceWhenAProviderHasTwoAccounts() {
    let response = respond(
      .waitAndResume, hit: F.hit(.claudeWork), situation(target: nil, accounts: F.fourAccounts))
    XCTAssertEqual(
      text(response), "Claude Work 5-hour limit reached. Claude Work should continue on its own at T+3600.")
  }

  /// A reset 12 hours or more after the hit shows its date; a sooner one, its time.
  func testAResetDaysAwayShowsItsDate() {
    XCTAssertFalse(LimitResetTime(F.t0 + 12 * 3_600 - 1, after: F.t0).showsDate)
    XCTAssertTrue(LimitResetTime(F.t0 + 12 * 3_600, after: F.t0).showsDate)
  }

  // MARK: Claude's own setting (fold A)

  /// ⟲ Claude's auto-continue known off or not offered: it waits at its limit screen (paid options).
  /// The banner says to choose in the pane, Hand Off is offered, and nothing is typed (A1).
  func testAKnownOffSettingShowsTheLimitScreen() {
    let response = respond(.waitAndResume, situation(capabilities: ResumeCapabilities(claudeAutoContinue: .knownOff)))
    XCTAssertEqual(response.action, .waitForReset(.limitScreen))
    XCTAssertEqual(text(response), "Claude is waiting at its limit screen — choose in the pane.")
    XCTAssertEqual(response.buttons, [.handOffNow(F.target())])
    let disabled = respond(.waitAndResume, hit: F.hit(resetsAt: nil), situation(notice: .disabled))
    XCTAssertEqual(disabled.action, .waitForReset(.limitScreen))
    XCTAssertEqual(text(disabled), "Claude is waiting at its limit screen — choose in the pane.")
  }

  /// ⟲ The stale path: "check the pane and choose there"; Show Pane only focuses; Hand Off stays.
  func testClaudeDidNotContinueSaysCheckThePane() {
    let response = LimitResponder().claudeDidNotContinue(after: F.hit(), in: situation())
    XCTAssertEqual(response.action, .askOwner(.claudeAutoContinue))
    XCTAssertEqual(text(response), "Claude didn't continue on its own — check the pane and choose there.")
    XCTAssertEqual(response.buttons, [.showPane, .handOffNow(F.target())])
    XCTAssertEqual(response.buttons.first?.title, "Show Pane")
  }

  /// ⟲ Fold A: no banner or button ever says "press Enter" — on Claude's limit screen Enter can pick a
  /// paid option.
  func testNoTextSaysPressEnter() {
    var texts: [String] = []
    for policy in LimitPolicy.allCases {
      for session in sessions {
        for resetsAt in [reset, nil] {
          for isUsageOn in [true, false] {
            let situation = situation(capabilities: session.capabilities, notice: session.notice, isUsageOn: isUsageOn)
            let responder = LimitResponder(policy: policy)
            let hit = UsageLimitHit(
              subscription: session.hit.subscription, window: .fiveHour, resetsAt: resetsAt, observedAt: F.t0)
            for response in [
              responder.respond(to: hit, in: situation), responder.claudeDidNotContinue(after: hit, in: situation),
              responder.fallBack(to: hit, in: situation, handoffFailure: "the fresh session didn't start"),
            ] {
              texts += [text(response)] + response.buttons.map(\.title)
            }
          }
        }
      }
    }
    XCTAssertFalse(texts.isEmpty)
    for line in texts {
      XCTAssertFalse(line.localizedCaseInsensitiveContains("enter"), line)
    }
  }

  /// ⟲ Review F5: a reset already past at the hit is no reset time — no "should continue at <past>".
  func testAResetAlreadyPastIsNoResetTime() {
    let past = F.hit(resetsAt: F.t0 - 60)
    XCTAssertEqual(
      text(respond(.waitAndResume, hit: past, situation())), "Claude 5-hour limit reached. Resets: unknown.")
    let atTheHit = F.hit(.codexPersonal, resetsAt: F.t0)
    XCTAssertEqual(
      text(respond(.waitAndResume, hit: atTheHit, situation(capabilities: F.codexTyping))),
      "Codex 5-hour limit reached. Resets: unknown.")
  }

  /// CX5, I5: a reset whose time has passed, as a time and as a date: the words don't read as still to come.
  func testAPastResetsWords() {
    func words(_ reset: LimitResetTime) -> String {
      LimitBanner(subject: "Codex", window: .weekly, detail: .resetPassed(reset)).text(formatTime: F.timeText, formatDate: F.dateText)
    }
    let soon = LimitResetTime(reset, after: F.t0)
    XCTAssertEqual(words(soon), "Codex weekly limit reached. It was due to reset at \(F.timeText(reset)).")
    let far = LimitResetTime(F.t0 + 3 * 86_400, after: F.t0)
    XCTAssertEqual(words(far), "Codex weekly limit reached. It was due to reset \(F.dateText(F.t0 + 3 * 86_400)).")
  }
}
