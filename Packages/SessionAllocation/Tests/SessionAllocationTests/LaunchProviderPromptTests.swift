import XCTest
@testable import SessionAllocation

/// What an OPEN launch form says about its provider (R11–R13; plan §5.3, A8, R2; review-ask LOW-2,
/// LOW-4). Decided at each opening, and again with the NEWEST facts when the provider changes; newer
/// facts while an ask shows only bring it gains — it goes once its provider is no longer known not
/// ready, and it gains "Use <other>" once the other provider can take the session. Nothing asks
/// mid-view, and a shown "Use <other>" never goes away mid-view: a click then checks the facts of that
/// moment and says why it cannot switch, until the facts let it through again.
final class LaunchProviderPromptTests: XCTestCase {
  private func facts(
    claude: AccountReadiness, codex: AccountReadiness, atLimit: Set<Provider> = []
  ) -> LaunchReadiness {
    LaunchReadiness(
      providers: ProviderReadiness(accounts: [.claudePersonal: claude, .codexPersonal: codex]), atLimit: atLimit)
  }

  private func ask(_ prompt: LaunchProviderPrompt) -> LaunchProviderAsk? {
    if case .ask(let ask) = prompt.start { return ask }
    return nil
  }

  private func opened(
    _ provider: Provider = .claude, claude: AccountReadiness = .signedOut, codex: AccountReadiness = .ready,
    atLimit: Set<Provider> = []
  ) -> LaunchProviderPrompt {
    var prompt = LaunchProviderPrompt()
    prompt.opened(provider: provider, readiness: facts(claude: claude, codex: codex, atLimit: atLimit))
    return prompt
  }

  // MARK: Opening

  /// ⟲ An opening decides with `LaunchProviderChoice`, and says whether it asks (the caller then
  /// refreshes usage — R2).
  func testOpeningDecidesAndReportsAnAsk() {
    var prompt = LaunchProviderPrompt()
    let readiness = facts(claude: .signedOut, codex: .ready)

    XCTAssertTrue(prompt.opened(provider: .claude, readiness: readiness))
    XCTAssertEqual(prompt.start, LaunchProviderChoice.start(provider: .claude, readiness: readiness))
    XCTAssertTrue(prompt.isOpen)
  }

  /// ⟲ A quiet opening does not report an ask, so nothing refreshes.
  func testAQuietOpeningDoesNotReportAnAsk() {
    var prompt = LaunchProviderPrompt()
    XCTAssertFalse(prompt.opened(provider: .claude, readiness: facts(claude: .unknown, codex: .ready)))
    XCTAssertEqual(prompt.start, .quiet)
  }

  /// ⟲ Each opening decides again, with the facts of that moment.
  func testEachOpeningDecidesAgain() {
    var prompt = opened()
    prompt.closed()
    XCTAssertEqual(prompt.start, .quiet, "a closed form says nothing")
    XCTAssertFalse(prompt.isOpen)

    prompt.opened(provider: .claude, readiness: facts(claude: .ready, codex: .ready))
    XCTAssertEqual(prompt.start, .quiet)
    prompt.closed()

    prompt.opened(provider: .claude, readiness: facts(claude: .noSubscriptionSignIn, codex: .ready))
    XCTAssertEqual(ask(prompt)?.readiness, .noSubscriptionSignIn)
  }

  // MARK: Chase's picks while open

  /// ⟲ R11: picking a signed-out provider by hand while the form shows gets the same ask as the default
  /// pick — with "Use Codex".
  func testAPickWhileOpenGetsTheSameAsk() {
    var prompt = opened(.codex)
    XCTAssertEqual(prompt.start, .quiet)

    prompt.picked(provider: .claude)

    XCTAssertEqual(ask(prompt)?.fix, .signIn)
    XCTAssertEqual(ask(prompt)?.switchTo, .codex)
  }

  /// Taking the switch moves the form to a ready provider: quiet.
  func testTakingTheSwitchQuietsTheForm() {
    var prompt = opened()
    XCTAssertEqual(prompt.useOther(now: facts(claude: .signedOut, codex: .ready)), .codex)

    prompt.picked(provider: .codex)

    XCTAssertEqual(prompt.start, .quiet)
  }

  /// A pick while closed changes nothing: the next opening decides.
  func testAPickWhileClosedSaysNothing() {
    var prompt = LaunchProviderPrompt()
    prompt.picked(provider: .claude)
    XCTAssertEqual(prompt.start, .quiet)
    XCTAssertFalse(prompt.isOpen)
  }

  // MARK: Readiness while open

  /// ⟲ Nothing asks mid-view (A8): a reading that makes the provider not ready while the form shows
  /// changes nothing by itself.
  func testAWorseReadingWhileOpenChangesNothing() {
    var prompt = opened(claude: .unknown)

    prompt.readinessChanged(facts(claude: .noSubscriptionSignIn, codex: .ready), provider: .claude)

    XCTAssertEqual(prompt.start, .quiet)
  }

  /// ⟲ Review-ask LOW-4: a provider change decides with the NEWEST facts — a pick of Claude after a
  /// reading showed it not ready asks, and after Codex signed out it offers no "Use Codex".
  func testAPickDecidesWithTheNewestFacts() {
    var prompt = opened(claude: .unknown)
    prompt.readinessChanged(facts(claude: .noSubscriptionSignIn, codex: .ready), provider: .claude)
    prompt.picked(provider: .codex)
    prompt.picked(provider: .claude)
    XCTAssertEqual(ask(prompt)?.readiness, .noSubscriptionSignIn, "the newest reading of Claude")
    XCTAssertEqual(ask(prompt)?.switchTo, .codex)

    prompt.readinessChanged(facts(claude: .noSubscriptionSignIn, codex: .signedOut), provider: .claude)
    XCTAssertEqual(ask(prompt)?.switchTo, .codex, "a shown button stays (R13)")
    prompt.picked(provider: .codex)
    prompt.picked(provider: .claude)
    XCTAssertNotNil(ask(prompt))
    XCTAssertNil(ask(prompt)?.switchTo, "a new decision takes the loss: Codex is signed out now")
  }

  /// ⟲ R2: a refresh that reads the asked provider signed in withdraws the stale ask at once, and a
  /// later pick does not bring it back.
  func testABetterReadingWhileOpenWithdrawsTheAsk() {
    var prompt = opened(claude: .noSubscriptionSignIn)

    prompt.readinessChanged(facts(claude: .ready, codex: .ready), provider: .claude)
    XCTAssertEqual(prompt.start, .quiet)

    prompt.picked(provider: .claude)
    XCTAssertEqual(prompt.start, .quiet, "the stale failure must not re-show")
  }

  /// An unclear newer reading (a probe error → unknown) also withdraws: unknown never asks.
  func testAnUnknownReadingWhileOpenWithdrawsTheAsk() {
    var prompt = opened(claude: .noSubscriptionSignIn)

    prompt.readinessChanged(facts(claude: .unknown, codex: .ready), provider: .claude)

    XCTAssertEqual(prompt.start, .quiet)
  }

  /// ⟲ The other provider becoming ready while the ask shows adds "Use Codex"; the form stays on Claude.
  func testTheOtherProviderBecomingReadyAddsUseOther() {
    var prompt = opened(codex: .noSubscriptionSignIn)
    XCTAssertNil(ask(prompt)?.switchTo)

    prompt.readinessChanged(facts(claude: .signedOut, codex: .ready), provider: .claude)

    XCTAssertEqual(ask(prompt)?.provider, .claude, "still about the form's provider")
    XCTAssertEqual(ask(prompt)?.switchTo, .codex)
  }

  /// ⟲ R12: the other provider leaving its limit while the ask shows adds "Use Codex".
  func testTheOtherProviderLeavingItsLimitAddsUseOther() {
    var prompt = opened(atLimit: [.codex])
    XCTAssertNil(ask(prompt)?.switchTo)

    prompt.readinessChanged(facts(claude: .signedOut, codex: .ready), provider: .claude)

    XCTAssertEqual(ask(prompt)?.switchTo, .codex)
  }

  /// A8: the other provider becoming ready never adds an ask to a quiet form.
  func testTheOtherProviderBecomingReadyKeepsAQuietFormQuiet() {
    var prompt = opened(claude: .unknown, codex: .signedOut)

    prompt.readinessChanged(facts(claude: .unknown, codex: .ready), provider: .claude)

    XCTAssertEqual(prompt.start, .quiet)
  }

  /// ⟲ Review L2: a gain for the OTHER provider is kept too. After Use Codex, a reading that shows
  /// Claude signed in, then a pick of Claude: no stale "Claude is signed out" ask.
  func testEveryGainIsKeptForLaterPicks() {
    var prompt = opened(codex: .unknown)
    prompt.picked(provider: .codex)

    prompt.readinessChanged(facts(claude: .ready, codex: .unknown), provider: .codex)
    XCTAssertEqual(prompt.start, .quiet)

    prompt.picked(provider: .claude)
    XCTAssertEqual(prompt.start, .quiet, "Claude's state got better while Codex was picked")
  }

  /// A reading while closed changes nothing.
  func testAReadingWhileClosedSaysNothing() {
    var prompt = LaunchProviderPrompt()
    prompt.readinessChanged(facts(claude: .ready, codex: .ready), provider: .claude)
    XCTAssertEqual(prompt.start, .quiet)
    XCTAssertFalse(prompt.isOpen)
  }

  // MARK: R13: Use <other> stays, and a click says why it cannot switch

  /// ⟲ R13: the other provider stops being ready while the ask shows — the button stays, a click fails
  /// with a plain message, and the form stays on Claude.
  func testTheButtonStaysAndAClickSaysWhyWhenTheOtherStopsBeingReady() {
    var prompt = opened()
    let shown = prompt.start
    let now = facts(claude: .signedOut, codex: .signedOut)

    prompt.readinessChanged(now, provider: .claude)
    XCTAssertEqual(prompt.start, shown, "the button stays until the form opens again")

    XCTAssertNil(prompt.useOther(now: now))
    XCTAssertEqual(prompt.switchFailure, "Codex is signed out. This session stays on Claude.")
    XCTAssertEqual(prompt.start, shown)
  }

  /// ⟲ R12 + R13: the other provider reaching its limit while the ask shows — the button stays, and a
  /// click says it is at its limit.
  func testAClickSaysWhenTheOtherReachedItsLimit() {
    var prompt = opened()
    let now = facts(claude: .signedOut, codex: .ready, atLimit: [.codex])

    prompt.readinessChanged(now, provider: .claude)
    XCTAssertEqual(ask(prompt)?.switchTo, .codex)

    XCTAssertNil(prompt.useOther(now: now))
    XCTAssertEqual(prompt.switchFailure, "Codex is at its usage limit. This session stays on Claude.")
  }

  /// ⟲ A click with the other provider still ready — or now unknown — switches, and clears a message
  /// an earlier click left.
  func testAClickSwitchesWhileNothingKnownBlocksIt() {
    var prompt = opened()
    XCTAssertNil(prompt.useOther(now: facts(claude: .signedOut, codex: .signedOut)))
    XCTAssertNotNil(prompt.switchFailure)

    XCTAssertEqual(prompt.useOther(now: facts(claude: .signedOut, codex: .unknown)), .codex)
    XCTAssertNil(prompt.switchFailure)
  }

  /// No button, no switch and no message: an ask with no "Use <other>", or a quiet form.
  func testAClickWithNoButtonDoesNothing() {
    var alone = opened(codex: .signedOut)
    XCTAssertNil(alone.useOther(now: facts(claude: .signedOut, codex: .ready)))
    XCTAssertNil(alone.switchFailure)

    var quiet = opened(claude: .ready)
    XCTAssertNil(quiet.useOther(now: facts(claude: .ready, codex: .ready)))
    XCTAssertNil(quiet.switchFailure)
  }

  /// ⟲ Review-ask LOW-2: the message goes once the facts would let the click through — Codex signed
  /// back in — though the ask itself did not change.
  func testTheMessageGoesOnceTheOtherProviderIsReadyAgain() {
    var prompt = opened()
    _ = prompt.useOther(now: facts(claude: .signedOut, codex: .signedOut))
    prompt.readinessChanged(facts(claude: .signedOut, codex: .signedOut), provider: .claude)
    XCTAssertNotNil(prompt.switchFailure, "still signed out: the message stays")
    let shown = prompt.start

    prompt.readinessChanged(facts(claude: .signedOut, codex: .ready), provider: .claude)

    XCTAssertEqual(prompt.start, shown)
    XCTAssertNil(prompt.switchFailure)
  }

  /// ⟲ The ask shows, so the form holds Launch (review-ask MED b); quiet does not.
  func testAnAskHoldsLaunch() {
    XCTAssertTrue(opened().start.isAsk)
    XCTAssertFalse(opened(claude: .ready).start.isAsk)
    XCTAssertFalse(opened(claude: .unknown).start.isAsk)
  }

  /// ⟲ The message goes when the ask changes — withdrawn by a sign-in, or the form closed.
  func testTheMessageGoesWhenTheAskChanges() {
    var prompt = opened()
    _ = prompt.useOther(now: facts(claude: .signedOut, codex: .signedOut))

    prompt.readinessChanged(facts(claude: .ready, codex: .signedOut), provider: .claude)
    XCTAssertNil(prompt.switchFailure)

    var closing = opened()
    _ = closing.useOther(now: facts(claude: .signedOut, codex: .signedOut))
    closing.closed()
    XCTAssertNil(closing.switchFailure)
  }
}
