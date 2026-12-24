import XCTest
@testable import SessionAllocation

/// Chase's ruling R23 (2026-10-02): Relaunch on an exited agent whose account is known not ready asks
/// the same way New Session does (R11–R14) — the fix as the primary action, "Use <other>" as the
/// secondary only while the other provider is ready and not at its limit — and the relaunch does not
/// run while the ask is up. Ready or unknown relaunches exactly as before. A resume belongs to one CLI
/// and one account, so the session's own account decides, the ask names it where "Claude" alone would
/// be ambiguous or false (corc MED-1), and "Use <other>" starts a NEW conversation. The popover never
/// closes on its own: an ask that newer facts take away becomes "… is ready now." with Relaunch (MED-2)
/// only while the account reads ready, "CommandOS can't tell …" while it reads unknown, and the ask again
/// once it is known not ready; its Relaunch checks the facts of now (review-relaunch2 MED-1).
final class RelaunchProviderPromptTests: XCTestCase {
  private let session = UUID()
  private let otherSession = UUID()

  /// What a relaunch of `account`'s session reads: that account's state, and Codex's best.
  private func facts(
    claude: AccountReadiness, codex: AccountReadiness, atLimit: Set<Provider> = [], of account: Subscription = .claudePersonal
  ) -> LaunchReadiness {
    LaunchReadiness(
      providers: ProviderReadiness(accounts: [account: claude, .codexPersonal: codex]), atLimit: atLimit
    ).relaunching(account, accountReadiness: claude)
  }

  private func ask(_ prompt: RelaunchProviderPrompt) -> LaunchProviderAsk? {
    if case .ask(let ask) = prompt.shown { return ask }
    return nil
  }

  private func click(
    _ prompt: inout RelaunchProviderPrompt, _ id: UUID? = nil, claude: AccountReadiness, codex: AccountReadiness = .ready,
    atLimit: Set<Provider> = [], account: Subscription = .claudePersonal, providerAccounts: Int = 1
  ) -> RelaunchProviderPrompt.Click {
    prompt.clicked(
      id ?? session, subscription: account, providerAccounts: providerAccounts,
      readiness: facts(claude: claude, codex: codex, atLimit: atLimit, of: account))
  }

  private func asking(
    claude: AccountReadiness = .signedOut, codex: AccountReadiness = .ready, atLimit: Set<Provider> = [],
    account: Subscription = .claudePersonal, providerAccounts: Int = 1
  ) -> RelaunchProviderPrompt {
    var prompt = RelaunchProviderPrompt()
    XCTAssertEqual(
      click(&prompt, claude: claude, codex: codex, atLimit: atLimit, account: account, providerAccounts: providerAccounts),
      .ask(opened: true))
    return prompt
  }

  // MARK: Which actions show

  /// ⟲ Every state of the session's account × every state of the other provider (and its limit): ready
  /// or unknown relaunches with no ask; a not-ready account asks with the fix its state needs, and offers
  /// "Use Codex" only while Codex is ready and not at its limit (R11, R12).
  func testEveryReadinessStateAndTheOtherProvidersStateDecideTheActions() {
    for claude in AccountReadiness.allCases {
      for codex in AccountReadiness.allCases {
        for atLimit in [Set<Provider>(), [.codex]] {
          var prompt = RelaunchProviderPrompt()
          let result = click(&prompt, claude: claude, codex: codex, atLimit: atLimit)
          let label = "\(claude) / codex \(codex) / at limit \(atLimit)"
          guard let fix = LaunchProviderFix(claude) else {
            XCTAssertEqual(result, .relaunch, label)
            XCTAssertNil(prompt.shown, label)
            XCTAssertNil(prompt.session, label)
            continue
          }
          XCTAssertEqual(result, .ask(opened: true), label)
          XCTAssertEqual(ask(prompt)?.fix, fix, label)
          XCTAssertEqual(ask(prompt)?.provider, .claude, label)
          XCTAssertEqual(ask(prompt)?.switchTo, codex == .ready && atLimit.isEmpty ? .codex : nil, label)
          XCTAssertEqual(prompt.session, session, label)
        }
      }
    }
  }

  /// ⟲ With one account of the provider on this Mac it is New Session's ask, word for word (R23: "asks
  /// the same way New Session does") — but for a missing account, which it names (below).
  func testItIsTheSameAskAsNewSession() {
    for claude in [AccountReadiness.notInstalled, .signedOut, .noSubscriptionSignIn] {
      var prompt = RelaunchProviderPrompt()
      _ = click(&prompt, claude: claude)
      XCTAssertEqual(
        prompt.shown, .ask(LaunchProviderAsk(provider: .claude, readiness: claude, switchTo: .codex)!), "\(claude)")
      XCTAssertEqual(
        LaunchProviderChoice.start(provider: .claude, readiness: facts(claude: claude, codex: .ready)), .ask(ask(prompt)!),
        "\(claude)")
    }
  }

  /// ⟲ A resume runs on the session's own account: a signed-out Claude Personal asks even while Claude
  /// Work is signed in, and a Claude Work session relaunches. The other provider is judged by its best
  /// account: "Use Codex" starts a new session on any.
  func testTheSessionsOwnAccountDecidesNotItsProvidersBest() {
    let board = ReadinessBoard(facts: [
      .claudePersonal: AccountReadinessFacts(isInstalled: true, hasAccountFolder: true, usage: .unknown, signInCheck: .signedOut),
      .claudeWork: AccountReadinessFacts(isInstalled: true, hasAccountFolder: true, usage: .signedIn),
      .codexPersonal: AccountReadinessFacts(isInstalled: true, hasAccountFolder: true, usage: .unknown, signInCheck: .signedOut),
      .codexWork: AccountReadinessFacts(isInstalled: true, hasAccountFolder: true, usage: .signedIn),
    ])
    let launch = LaunchReadiness(providers: board.providers)
    XCTAssertEqual(launch.providers[.claude], .ready, "New Session would not ask")

    var prompt = RelaunchProviderPrompt()
    let personal = launch.relaunching(.claudePersonal, accountReadiness: board.accounts[.claudePersonal] ?? .unknown)
    XCTAssertEqual(
      prompt.clicked(session, subscription: .claudePersonal, providerAccounts: 2, readiness: personal), .ask(opened: true))
    XCTAssertEqual(ask(prompt)?.readiness, .signedOut)
    XCTAssertEqual(ask(prompt)?.switchTo, .codex, "Codex Work is ready")

    prompt.closed()
    let work = launch.relaunching(.claudeWork, accountReadiness: board.accounts[.claudeWork] ?? .unknown)
    XCTAssertEqual(prompt.clicked(session, subscription: .claudeWork, providerAccounts: 2, readiness: work), .relaunch)
  }

  /// ⟲ An account the board has no facts for is unknown: it relaunches as before (no false prompts).
  func testAnAccountWithNoFactsRelaunches() {
    let launch = LaunchReadiness(providers: ProviderReadiness(accounts: [.claudePersonal: .signedOut]))
    var prompt = RelaunchProviderPrompt()
    let result = prompt.clicked(
      session, subscription: .claudeWork, providerAccounts: 1,
      readiness: launch.relaunching(.claudeWork, accountReadiness: .unknown))
    XCTAssertEqual(result, .relaunch)
  }

  // MARK: Naming the account (corc MED-1)

  /// ⟲ With more than one account of the provider on this Mac, the ask names the session's account: its
  /// line, its fix and the fix's help tag. Installing the CLI stays the provider's.
  func testTwoAccountsNameTheSessionsAccount() {
    let signedOut = asking(account: .claudeWork, providerAccounts: 2)
    XCTAssertEqual(ask(signedOut)?.message, "Claude Work is signed out.")
    XCTAssertEqual(ask(signedOut)?.fixTitle, "Sign In to Claude Work…")
    XCTAssertEqual(ask(signedOut)?.fixHelp, "Run Claude's own sign-in for Claude Work in a new session")

    let apiKey = asking(claude: .noSubscriptionSignIn, account: .claudeWork, providerAccounts: 2)
    XCTAssertEqual(ask(apiKey)?.message, "Claude Work isn't signed in to a plan.")

    let notInstalled = asking(claude: .notInstalled, account: .claudeWork, providerAccounts: 2)
    XCTAssertEqual(ask(notInstalled)?.message, "Claude isn't installed. Restart Corc after you install it.")
    XCTAssertEqual(ask(notInstalled)?.fixTitle, "Install Claude…")
  }

  /// ⟲ The session's account folder is the missing one: the ask names it even with one account on this
  /// Mac — "No Claude account" would be false while Claude Personal is set up.
  func testTheMissingAccountIsNamed() {
    let missing = asking(claude: .noAccount, account: .claudeWork, providerAccounts: 1)
    XCTAssertEqual(ask(missing)?.message, "No Claude Work account on this Mac. Restart Corc after you set one up.")
    XCTAssertEqual(ask(missing)?.fixTitle, "Set Up Claude Work…")
    XCTAssertEqual(ask(missing)?.fixHelp, "Open Claude's setup page in your browser")
  }

  /// ⟲ One account, not missing: the provider's name only, as New Session says it.
  func testOneAccountKeepsTheProvidersName() {
    let prompt = asking(account: .claudePersonal, providerAccounts: 1)
    XCTAssertEqual(ask(prompt)?.message, "Claude is signed out.")
    XCTAssertEqual(ask(prompt)?.fixTitle, "Sign In to Claude…")
    XCTAssertEqual(ask(prompt)?.fixHelp, "Run Claude's own sign-in in a new session")
  }

  /// ⟲ A gain mid-view (Use Codex appears) keeps the account's name.
  func testTheNameSurvivesAGain() {
    var prompt = asking(codex: .signedOut, account: .claudeWork, providerAccounts: 2)

    prompt.readinessChanged(facts(claude: .signedOut, codex: .ready, of: .claudeWork))

    XCTAssertEqual(ask(prompt)?.switchTo, .codex)
    XCTAssertEqual(ask(prompt)?.message, "Claude Work is signed out.")
  }

  /// ⟲ R13's line names the account the session stays on.
  func testWhyUseOtherFailedNamesTheAccount() {
    var prompt = asking(account: .claudeWork, providerAccounts: 2)
    XCTAssertNil(prompt.useOther(now: facts(claude: .signedOut, codex: .signedOut, of: .claudeWork)))
    XCTAssertEqual(prompt.switchFailure, "Codex is signed out. This session stays on Claude Work.")
  }

  // MARK: The relaunch never runs while the ask is up

  /// ⟲ A second click while the ask shows keeps it — even with facts that now read ready: only newer
  /// facts take the ask away (`readinessChanged`), and a click never relaunches past it.
  func testRelaunchNeverRunsWhileTheAskIsUp() {
    var prompt = asking()

    let again = click(&prompt, claude: .ready)

    XCTAssertEqual(again, .ask(opened: false), "a click while the ask is up relaunched")
    XCTAssertEqual(ask(prompt)?.fix, .signIn)
    XCTAssertTrue(prompt.isShowing(about: session))
  }

  /// ⟲ Once the ask is closed, the next click decides again with the facts of that moment.
  func testAClosedAskDecidesAgainOnTheNextClick() {
    var prompt = asking()
    prompt.closed()
    XCTAssertNil(prompt.shown)
    XCTAssertNil(prompt.session)

    XCTAssertEqual(click(&prompt, claude: .ready), .relaunch)
    XCTAssertEqual(click(&prompt, claude: .signedOut), .ask(opened: true))
  }

  /// ⟲ Another session's click moves the one ask to it.
  func testAnotherSessionsClickTakesTheAsk() {
    var prompt = asking()

    let result = click(&prompt, otherSession, claude: .noSubscriptionSignIn)

    XCTAssertEqual(result, .ask(opened: true))
    XCTAssertTrue(prompt.isShowing(about: otherSession))
    XCTAssertFalse(prompt.isShowing(about: session))
    XCTAssertEqual(ask(prompt)?.readiness, .noSubscriptionSignIn)
  }

  /// ⟲ Another session's click that relaunches closes the ask it found.
  func testAnotherSessionsRelaunchClosesTheAsk() {
    var prompt = asking()

    XCTAssertEqual(click(&prompt, otherSession, claude: .ready), .relaunch)
    XCTAssertNil(prompt.session)
    XCTAssertNil(prompt.shown)
  }

  // MARK: Newer facts: the popover never closes on its own (corc MED-2)

  /// ⟲ R2: newer facts that read the account ready take the ask away — but the popover stays, saying so,
  /// with Relaunch: nothing relaunches until the user picks it, and a Return meant for the popover never
  /// lands in a terminal.
  func testReadyFactsTurnTheAskIntoReadyNow() {
    var prompt = asking(account: .claudeWork, providerAccounts: 2)

    prompt.readinessChanged(facts(claude: .ready, codex: .ready, of: .claudeWork))

    XCTAssertEqual(prompt.shown, .readyNow("Claude Work is ready now."))
    XCTAssertTrue(prompt.isShowing(about: session), "the popover closed on its own")
    XCTAssertNil(prompt.signIn(), "no fix once ready")
    XCTAssertNil(prompt.useOther(now: facts(claude: .ready, codex: .ready, of: .claudeWork)))
    XCTAssertTrue(prompt.isShowing(about: session))
  }

  /// ⟲ Ready now: the popover's Relaunch relaunches and closes; a ⟲ click relaunches too.
  func testReadyNowRelaunchesOnTheUsersClick() {
    var prompt = asking()
    prompt.readinessChanged(facts(claude: .ready, codex: .ready))

    XCTAssertEqual(prompt.relaunchNow(now: facts(claude: .ready, codex: .ready)), .relaunch)
    XCTAssertNil(prompt.shown)
    XCTAssertNil(prompt.session)
    XCTAssertNil(prompt.relaunchNow(now: facts(claude: .ready, codex: .ready)), "only once")

    var clicked = asking()
    clicked.readinessChanged(facts(claude: .ready, codex: .ready))
    XCTAssertEqual(click(&clicked, claude: .ready), .relaunch)
    XCTAssertNil(clicked.shown)
  }

  /// ⟲ While the ask shows, the popover offers no Relaunch: `relaunchNow` does nothing.
  func testRelaunchNowNeedsReadyNow() {
    var prompt = asking()
    XCTAssertNil(prompt.relaunchNow(now: facts(claude: .ready, codex: .ready)))
    XCTAssertTrue(prompt.isShowing(about: session))
    XCTAssertEqual(ask(prompt)?.fix, .signIn)
  }

  // MARK: Ready now only when ready (review-relaunch2 MED-1)

  /// ⟲ An account that newer facts read unknown is not ready: the popover says CommandOS can't tell, never
  /// "ready now", and keeps Relaunch — a click resumes at once when CommandOS cannot tell (R23).
  func testUnknownFactsSayCommandOSCannotTell() {
    var named = asking(account: .claudeWork, providerAccounts: 2)
    named.readinessChanged(facts(claude: .unknown, codex: .ready, of: .claudeWork))
    XCTAssertEqual(named.shown, .cannotTell("Corc can't tell if Claude Work is ready now."))
    XCTAssertTrue(named.isShowing(about: session), "the popover closed on its own")
    XCTAssertNil(named.signIn(), "no fix while it cannot tell")

    var unnamed = asking()
    unnamed.readinessChanged(facts(claude: .unknown, codex: .ready))
    XCTAssertEqual(unnamed.shown, .cannotTell("Corc can't tell if Claude is ready now."))
  }

  /// ⟲ After "can't tell" or "ready now", the popover keeps following the facts: known not ready asks
  /// again — with the facts of now, so "Use Codex" shows only while Codex can take a session — ready
  /// says "ready now", unknown says "can't tell". It never closes on its own.
  func testThePopoverKeepsFollowingTheFacts() {
    var prompt = asking(account: .claudeWork, providerAccounts: 2)

    prompt.readinessChanged(facts(claude: .unknown, codex: .ready, of: .claudeWork))
    prompt.readinessChanged(facts(claude: .signedOut, codex: .signedOut, of: .claudeWork))
    XCTAssertEqual(ask(prompt)?.message, "Claude Work is signed out.", "unknown → not ready did not ask again")
    XCTAssertNil(ask(prompt)?.switchTo, "the ask came back with old facts")

    prompt.readinessChanged(facts(claude: .ready, codex: .ready, of: .claudeWork))
    XCTAssertEqual(prompt.shown, .readyNow("Claude Work is ready now."))

    prompt.readinessChanged(facts(claude: .noSubscriptionSignIn, codex: .ready, of: .claudeWork))
    XCTAssertEqual(ask(prompt)?.message, "Claude Work isn't signed in to a plan.", "ready → not ready did not ask again")
    XCTAssertEqual(ask(prompt)?.switchTo, .codex)

    prompt.readinessChanged(facts(claude: .ready, codex: .ready, of: .claudeWork))
    prompt.readinessChanged(facts(claude: .unknown, codex: .ready, of: .claudeWork))
    XCTAssertEqual(prompt.shown, .cannotTell("Corc can't tell if Claude Work is ready now."))
    XCTAssertTrue(prompt.isShowing(about: session))
  }

  /// ⟲ The popover's Relaunch checks the facts of now, as "Use <other>" does (R13): a "ready now" that
  /// went stale — the account is known not ready again — asks again (and reads usage again, R2) instead
  /// of relaunching. "Can't tell" relaunches, as a click does when CommandOS cannot tell.
  func testThePopoversRelaunchChecksTheFactsOfNow() {
    var stale = asking()
    stale.readinessChanged(facts(claude: .ready, codex: .ready))

    XCTAssertEqual(stale.relaunchNow(now: facts(claude: .signedOut, codex: .ready)), .ask(opened: true))
    XCTAssertEqual(ask(stale)?.fix, .signIn, "a stale ready now relaunched")
    XCTAssertTrue(stale.isShowing(about: session))
    XCTAssertNil(stale.relaunchNow(now: facts(claude: .ready, codex: .ready)), "the ask has no Relaunch")

    var cannotTell = asking()
    cannotTell.readinessChanged(facts(claude: .unknown, codex: .ready))
    XCTAssertEqual(cannotTell.relaunchNow(now: facts(claude: .unknown, codex: .ready)), .relaunch)
    XCTAssertNil(cannotTell.shown)
  }

  /// ⟲ The same session's ⟲ click checks the facts of now too: past a stale "ready now" or "can't tell",
  /// an account known not ready asks again instead of relaunching.
  func testTheSameSessionsClickChecksTheFactsOfNow() {
    for settled in [AccountReadiness.ready, .unknown] {
      var prompt = asking()
      prompt.readinessChanged(facts(claude: settled, codex: .ready))

      XCTAssertEqual(click(&prompt, claude: .notInstalled), .ask(opened: true), "\(settled)")
      XCTAssertEqual(ask(prompt)?.fix, .install, "\(settled): the ask has the facts of now")
      XCTAssertTrue(prompt.isShowing(about: session), "\(settled)")
    }
  }

  // MARK: The "Make Codex my default" box (R14; review-relaunch2 r3 NIT)

  /// ⟲ The box keeps its check for the life of the session's popover: through "can't tell" or "ready now"
  /// and back to the ask — by newer facts, by the popover's Relaunch, or by a ⟲ click — and through a "Use
  /// Codex" click that could not switch. The view that draws the box is built anew each time the ask comes
  /// back, so it cannot keep the check itself.
  func testTheBoxKeepsItsCheckWhileThePopoverIsAboutTheSession() {
    for settled in [AccountReadiness.unknown, .ready] {
      var prompt = asking()
      prompt.makesDefault = true

      prompt.readinessChanged(facts(claude: settled, codex: .ready))
      XCTAssertNil(ask(prompt), "\(settled): the popover still asks")
      prompt.readinessChanged(facts(claude: .signedOut, codex: .ready))
      XCTAssertNotNil(ask(prompt), "\(settled)")
      XCTAssertTrue(prompt.makesDefault, "\(settled): facts that brought the ask back cleared the box")

      prompt.readinessChanged(facts(claude: settled, codex: .ready))
      XCTAssertEqual(prompt.relaunchNow(now: facts(claude: .signedOut, codex: .ready)), .ask(opened: true))
      XCTAssertTrue(prompt.makesDefault, "\(settled): the popover's Relaunch that asked again cleared the box")

      prompt.readinessChanged(facts(claude: settled, codex: .ready))
      XCTAssertEqual(click(&prompt, claude: .signedOut), .ask(opened: true))
      XCTAssertTrue(prompt.makesDefault, "\(settled): a ⟲ click that asked again cleared the box")

      XCTAssertNil(prompt.useOther(now: facts(claude: .signedOut, codex: .signedOut)))
      XCTAssertTrue(prompt.makesDefault, "\(settled): a Use Codex that could not switch cleared the box")
    }
  }

  /// ⟲ Each popover opens unchecked (R14: one session only, unless Chase checks it): after the popover
  /// closes — dismissed, its relaunch run, or an action taken — and when another session's Relaunch takes
  /// it.
  func testEachPopoverOpensWithTheBoxUnchecked() {
    var dismissed = asking()
    dismissed.makesDefault = true
    dismissed.closed()
    XCTAssertFalse(dismissed.makesDefault)
    XCTAssertEqual(click(&dismissed, claude: .signedOut), .ask(opened: true))
    XCTAssertFalse(dismissed.makesDefault, "the same session's next popover opened checked")

    var relaunched = asking()
    relaunched.makesDefault = true
    relaunched.readinessChanged(facts(claude: .ready, codex: .ready))
    XCTAssertEqual(relaunched.relaunchNow(now: facts(claude: .ready, codex: .ready)), .relaunch)
    XCTAssertFalse(relaunched.makesDefault)

    var switched = asking()
    switched.makesDefault = true
    XCTAssertNotNil(switched.useOther(now: facts(claude: .signedOut, codex: .ready)))
    XCTAssertFalse(switched.makesDefault)

    var signedIn = asking()
    signedIn.makesDefault = true
    XCTAssertNotNil(signedIn.signIn())
    XCTAssertFalse(signedIn.makesDefault)

    var taken = asking()
    taken.makesDefault = true
    XCTAssertEqual(click(&taken, otherSession, claude: .signedOut), .ask(opened: true))
    XCTAssertTrue(taken.isShowing(about: otherSession))
    XCTAssertFalse(taken.makesDefault, "another session's popover opened checked")
  }

  /// ⟲ R13: the ask gains "Use Codex" once Codex can take a session, and never loses a shown one; a
  /// worse reading of the account never changes the fix.
  func testNewerFactsOnlyBringGains() {
    var prompt = asking(codex: .signedOut)
    XCTAssertNil(ask(prompt)?.switchTo)

    prompt.readinessChanged(facts(claude: .signedOut, codex: .ready))
    XCTAssertEqual(ask(prompt)?.switchTo, .codex)

    prompt.readinessChanged(facts(claude: .notInstalled, codex: .signedOut))
    XCTAssertEqual(ask(prompt)?.switchTo, .codex, "a shown Use Codex went away mid-view")
    XCTAssertEqual(ask(prompt)?.fix, .signIn)
  }

  /// ⟲ Newer facts with nothing showing change nothing: they never open an ask.
  func testNewerFactsNeverOpenAnAsk() {
    var prompt = RelaunchProviderPrompt()
    prompt.readinessChanged(facts(claude: .signedOut, codex: .ready))
    XCTAssertNil(prompt.shown)
    XCTAssertNil(prompt.session)
  }

  // MARK: The actions

  /// ⟲ "Use Codex" checks the facts now (R13): it starts a NEW session on Codex — the conversation
  /// stays on Claude — and the ask closes.
  func testUseOtherStartsANewSessionOnTheOtherProvider() {
    var prompt = asking()

    let change = prompt.useOther(now: facts(claude: .signedOut, codex: .ready))

    XCTAssertEqual(change, RelaunchSwitch(session: session, from: .claudePersonal, to: .codex))
    XCTAssertNil(prompt.session)
    XCTAssertNil(prompt.shown)
  }

  /// ⟲ R13: when Codex is now signed out or at its limit, nothing starts, the ask stays, and it says why.
  func testUseOtherThatCannotSwitchSaysWhy() {
    for (codex, atLimit, reason) in [
      (AccountReadiness.signedOut, Set<Provider>(), "Codex is signed out. This session stays on Claude."),
      (.ready, [.codex], "Codex is at its usage limit. This session stays on Claude."),
    ] {
      var prompt = asking()

      XCTAssertNil(prompt.useOther(now: facts(claude: .signedOut, codex: codex, atLimit: atLimit)))

      XCTAssertEqual(prompt.switchFailure, reason)
      XCTAssertTrue(prompt.isShowing(about: session))
      XCTAssertEqual(ask(prompt)?.switchTo, .codex)
    }
  }

  /// ⟲ With no "Use Codex" offered, the click starts nothing.
  func testUseOtherWithoutTheButtonStartsNothing() {
    var prompt = asking(codex: .signedOut)
    XCTAssertNil(prompt.useOther(now: facts(claude: .signedOut, codex: .ready)))
    XCTAssertTrue(prompt.isShowing(about: session))
  }

  /// ⟲ Sign In signs in the session's own account — the one its relaunch resumes on — and closes the
  /// ask, so the next click decides again. Install and Set Up offer no sign-in.
  func testSignInSignsInTheSessionsOwnAccount() {
    var prompt = asking(account: .claudeWork, providerAccounts: 2)

    XCTAssertEqual(prompt.signIn(), .claudeWork)
    XCTAssertNil(prompt.session)

    for state in [AccountReadiness.notInstalled, .noAccount] {
      var other = asking(claude: state)
      XCTAssertNil(other.signIn(), "\(state)")
      XCTAssertTrue(other.isShowing(about: session), "\(state)")
    }
  }

  // MARK: The new session's account

  /// ⟲ "Use Codex" takes Codex's account on the old session's side while it is ready, else the first
  /// ready one this Mac has; nil when none is ready.
  func testTheNewSessionTakesAReadyAccountOnTheSameSideFirst() {
    func board(personal: SignInSignal, work: SignInSignal) -> ReadinessBoard {
      ReadinessBoard(facts: [
        .codexPersonal: AccountReadinessFacts(isInstalled: true, hasAccountFolder: true, usage: personal),
        .codexWork: AccountReadinessFacts(isInstalled: true, hasAccountFolder: true, usage: work),
      ])
    }
    let both: [Workspace] = [.personal, .work]

    XCTAssertEqual(board(personal: .signedIn, work: .signedIn).readyAccount(of: .codex, preferring: .work, among: both), .work)
    XCTAssertEqual(
      board(personal: .signedIn, work: .noSubscriptionSignIn).readyAccount(of: .codex, preferring: .work, among: both),
      .personal)
    XCTAssertNil(
      board(personal: .signedIn, work: .signedIn).readyAccount(of: .codex, preferring: .personal, among: []),
      "an account this Mac does not have")
    XCTAssertNil(board(personal: .unknown, work: .unknown).readyAccount(of: .codex, preferring: .personal, among: both))
  }

  /// ⟲ corc LOW-4, review-relaunch2 LOW-2: the note names the new session's account only when it is on the
  /// OTHER side from the exited session's; the same side, no account, or no "Use Codex" names none.
  func testTheNoteNamesOnlyAnAccountOnTheOtherSide() throws {
    let offered = RelaunchAskShown.ask(
      try XCTUnwrap(LaunchProviderAsk(provider: .claude, readiness: .signedOut, switchTo: .codex)))
    var asked: [Provider] = []
    let personal: (Provider) -> Workspace? = { provider in
      asked.append(provider)
      return .personal
    }

    XCTAssertEqual(offered.otherSideAccount(from: .claudeWork, newSessionAccount: personal), .personal)
    XCTAssertEqual(asked, [.codex], "the new session's provider")
    XCTAssertNil(offered.otherSideAccount(from: .claudePersonal, newSessionAccount: personal), "the same side")
    XCTAssertNil(offered.otherSideAccount(from: .claudeWork) { _ in nil }, "no account")

    let alone = RelaunchAskShown.ask(
      try XCTUnwrap(LaunchProviderAsk(provider: .claude, readiness: .signedOut, switchTo: nil)))
    for shown in [alone, .readyNow("Claude is ready now."), .cannotTell("Corc can't tell if Claude is ready now.")] {
      XCTAssertNil(shown.otherSideAccount(from: .claudeWork, newSessionAccount: personal), "\(shown)")
    }
  }

  // MARK: Words

  /// ⟲ What "Use Codex" does on a Relaunch, under the ask and in its help tag: a new conversation, in
  /// the same folder or in a new Own copy, while this one stays on Claude. Nothing without the button.
  func testTheSwitchSaysItStartsANewConversation() throws {
    let offered = try XCTUnwrap(LaunchProviderAsk(provider: .claude, readiness: .signedOut, switchTo: .codex))
    XCTAssertEqual(
      offered.relaunchSwitchNote(inOwnCopy: false, otherSideAccount: nil),
      "Use Codex starts a new conversation in the same folder. This one stays on Claude.")
    XCTAssertEqual(
      offered.relaunchSwitchNote(inOwnCopy: true, otherSideAccount: nil),
      "Use Codex starts a new conversation in a new Own copy. This one stays on Claude.")
    XCTAssertEqual(
      offered.relaunchSwitchHelp(inOwnCopy: false, otherSideAccount: nil), "Start a new Codex session in the same folder")
    XCTAssertEqual(
      offered.relaunchSwitchHelp(inOwnCopy: true, otherSideAccount: nil), "Start a new Codex session in a new Own copy")

    let codex = try XCTUnwrap(LaunchProviderAsk(provider: .codex, readiness: .notInstalled, switchTo: .claude))
    XCTAssertEqual(
      codex.relaunchSwitchNote(inOwnCopy: false, otherSideAccount: nil),
      "Use Claude starts a new conversation in the same folder. This one stays on Codex.")

    let alone = try XCTUnwrap(LaunchProviderAsk(provider: .claude, readiness: .signedOut, switchTo: nil))
    XCTAssertNil(alone.relaunchSwitchNote(inOwnCopy: false, otherSideAccount: nil))
    XCTAssertNil(alone.relaunchSwitchHelp(inOwnCopy: true, otherSideAccount: nil))
  }

  /// ⟲ corc LOW-4: when the new session takes an account on the OTHER side, the note and the help tag
  /// name it; the line ends on the account the session stays on.
  func testTheSwitchNamesAnAccountOnTheOtherSide() throws {
    let named = try XCTUnwrap(
      LaunchProviderAsk(provider: .claude, readiness: .signedOut, switchTo: .codex, account: .work))
    XCTAssertEqual(
      named.relaunchSwitchNote(inOwnCopy: false, otherSideAccount: .personal),
      "Use Codex starts a new conversation with Codex Personal in the same folder. This one stays on Claude Work.")
    XCTAssertEqual(
      named.relaunchSwitchHelp(inOwnCopy: true, otherSideAccount: .personal),
      "Start a new Codex Personal session in a new Own copy")
  }
}
