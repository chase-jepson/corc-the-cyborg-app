import SessionAllocation
import SettingsCore
import XCTest

/// New Session's ask (provider parity PP4 #3, plan §5.3, A8; corc R2; review-pp4 M1, M3, L1; Chase's
/// rulings R11–R14, 2026-10-02). The draft lives as long as the app. At EACH opening it asks what
/// `LaunchProviderChoice` returns — the same ask for a hand pick as for the default (R11). It never
/// switches on its own. "Use <other>" checks the facts of the click (R13), switches this session only,
/// and with "Make <other> my default" checked also changes the Settings default (R14). An opening that
/// asks refreshes usage so a stale "not signed in" is read again.
@MainActor
final class NewSessionDraftReadinessTests: XCTestCase {
  private var refreshes = 0

  /// Claude and Codex each have a personal account; Claude also a work one. Claude is the default.
  private func makeDraft() -> (NewSessionDraft, SettingsStore) {
    let settings = SettingsStore(defaults: MemoryDefaults())
    let accounts: [Provider: [Workspace]] = [.claude: [.personal, .work], .codex: [.personal]]
    let draft = NewSessionDraft(
      settings: settings,
      selection: LaunchSelectionState(provider: settings.defaultProvider, workspace: .personal),
      accounts: NewSessionAccounts(
        seed: { provider, current in
          let available = accounts[provider] ?? []
          return current.flatMap { available.contains($0) ? $0 : nil } ?? available.first
        },
        suggestion: { _, _, _ in nil }),
      refreshUsage: { [weak self] in self?.refreshes += 1 })
    return (draft, settings)
  }

  private func readiness(
    claude: AccountReadiness, codex: AccountReadiness, atLimit: Set<Provider> = []
  ) -> LaunchReadiness {
    LaunchReadiness(
      providers: ProviderReadiness(accounts: [.claudePersonal: claude, .codexPersonal: codex]), atLimit: atLimit)
  }

  private var claudeSignedOut: LaunchReadiness { readiness(claude: .signedOut, codex: .ready) }

  private func ask(_ draft: NewSessionDraft) -> LaunchProviderAsk? {
    if case .ask(let ask) = draft.providerStart { return ask }
    return nil
  }

  // MARK: Each opening

  /// ⟲ Each opening, while the provider follows the default, asks — and the form stays on Claude.
  func testEachOpeningAsksWhileTheProviderFollowsTheDefault() throws {
    let (draft, _) = makeDraft()

    draft.agentControlsOpened(readiness: claudeSignedOut)
    let first = try XCTUnwrap(ask(draft))
    XCTAssertEqual(first.message, "Claude is signed out.")
    XCTAssertEqual(first.fixTitle, "Sign In to Claude…")
    XCTAssertEqual(first.switchTitle, "Use Codex")
    draft.closed()
    XCTAssertEqual(draft.providerStart, .quiet)

    draft.agentControlsOpened(readiness: claudeSignedOut)
    XCTAssertEqual(ask(draft), first, "decided again at the next opening")
    XCTAssertEqual(draft.provider, .claude)
  }

  /// ⟲ The form never switches on its own: asking moves neither the provider, the model nor the account.
  func testAskingNeverSwitchesTheProvider() {
    let (draft, settings) = makeDraft()

    draft.agentControlsOpened(readiness: readiness(claude: .notInstalled, codex: .ready))

    XCTAssertEqual(ask(draft)?.fix, .install)
    XCTAssertEqual(draft.provider, .claude)
    XCTAssertEqual(draft.model, settings.model(for: .claude))
    XCTAssertEqual(draft.selection.workspace, .personal)
  }

  /// Usage off reads unknown: nothing is said and nothing refreshes — today's behavior.
  func testUnknownReadinessIsQuietAndDoesNotRefresh() {
    let (draft, _) = makeDraft()

    draft.agentControlsOpened(readiness: readiness(claude: .unknown, codex: .unknown))

    XCTAssertEqual(draft.providerStart, .quiet)
    XCTAssertEqual(refreshes, 0)
  }

  // MARK: Hand picks get the same ask (R11)

  /// ⟲ R11: a hand-picked provider gets the same ask as the default — with "Use Codex".
  func testAHandPickedProviderGetsTheSameAsk() throws {
    let (draft, _) = makeDraft()
    draft.provider = .codex
    draft.provider = .claude

    draft.agentControlsOpened(readiness: claudeSignedOut)

    let asked = try XCTUnwrap(ask(draft))
    XCTAssertEqual(asked.fix, .signIn)
    XCTAssertEqual(asked.switchTo, .codex)
  }

  /// ⟲ R11: a typed model changes nothing about the ask, at opening or while the form shows.
  func testAHandPickedModelGetsTheSameAsk() throws {
    let (draft, _) = makeDraft()
    draft.agentControlsOpened(readiness: claudeSignedOut)
    let before = try XCTUnwrap(ask(draft))

    draft.model = "sonnet"
    XCTAssertEqual(ask(draft), before, "a model typed while the form shows")

    draft.closed()
    draft.agentControlsOpened(readiness: claudeSignedOut)
    XCTAssertEqual(ask(draft), before)
  }

  /// Picking a signed-out provider by hand while the form shows asks at once. With Codex already the
  /// default, there is no "Make Codex my default" checkbox.
  func testPickingASignedOutProviderWhileOpenAsks() throws {
    let (draft, settings) = makeDraft()
    settings.defaultProvider = .codex
    draft.agentControlsOpened(readiness: claudeSignedOut)
    XCTAssertEqual(draft.providerStart, .quiet)

    draft.provider = .claude

    let asked = try XCTUnwrap(ask(draft))
    XCTAssertEqual(asked.message, "Claude is signed out.")
    XCTAssertEqual(asked.switchTo, .codex)
    XCTAssertNil(asked.makeDefaultTitle(currentDefault: settings.defaultProvider))
  }

  // MARK: Use <other>

  /// ⟲ Choosing the other provider sets that provider's default model and re-picks the account.
  func testTakingTheSwitchSetsTheOtherProvidersDefaultModel() {
    let (draft, settings) = makeDraft()
    draft.agentControlsOpened(readiness: claudeSignedOut)

    draft.startOnOtherProvider(now: claudeSignedOut, makeDefault: false)

    XCTAssertEqual(draft.provider, .codex)
    XCTAssertEqual(draft.model, settings.model(for: .codex))
    XCTAssertEqual(draft.selection.workspace, .personal)
    XCTAssertEqual(draft.providerStart, .quiet)
  }

  /// ⟲ R14 unchecked: the switch is for this session only — the default stays, and the next opening is
  /// back on it and asks again.
  func testTheSwitchIsForThisSessionOnly() {
    let (draft, settings) = makeDraft()
    draft.agentControlsOpened(readiness: claudeSignedOut)
    draft.startOnOtherProvider(now: claudeSignedOut, makeDefault: false)
    draft.closed()

    draft.agentControlsOpened(readiness: claudeSignedOut)

    XCTAssertEqual(settings.defaultProvider, .claude)
    XCTAssertEqual(draft.provider, .claude)
    XCTAssertEqual(draft.model, settings.model(for: .claude))
    XCTAssertNotNil(ask(draft))
  }

  /// ⟲ R14 checked: "Use Codex" also makes Codex the Settings default, so the next opening starts on
  /// Codex with Codex's account.
  func testMakeDefaultChangesTheSettingsDefault() {
    let (draft, settings) = makeDraft()
    draft.selection.picked(.work)
    draft.agentControlsOpened(readiness: claudeSignedOut)

    draft.startOnOtherProvider(now: claudeSignedOut, makeDefault: true)
    XCTAssertEqual(settings.defaultProvider, .codex)
    XCTAssertEqual(draft.provider, .codex)
    draft.closed()

    draft.agentControlsOpened(readiness: claudeSignedOut)

    XCTAssertEqual(draft.provider, .codex)
    XCTAssertEqual(draft.model, settings.model(for: .codex))
    XCTAssertEqual(draft.selection.workspace, .personal, "Codex's account, not Claude's Work pick")
    XCTAssertEqual(draft.providerStart, .quiet)
  }

  /// ⟲ R13: a click that finds Codex now signed out says why and moves nothing — the default neither.
  func testAClickThatFindsTheOtherProviderNotReadySaysWhy() {
    let (draft, settings) = makeDraft()
    draft.agentControlsOpened(readiness: claudeSignedOut)
    let now = readiness(claude: .signedOut, codex: .signedOut)
    draft.readinessChanged(now)
    XCTAssertEqual(ask(draft)?.switchTo, .codex, "the button stays until the popover opens again")

    draft.startOnOtherProvider(now: now, makeDefault: true)

    XCTAssertEqual(draft.switchFailure, "Codex is signed out. This session stays on Claude.")
    XCTAssertEqual(draft.provider, .claude)
    XCTAssertEqual(draft.model, settings.model(for: .claude))
    XCTAssertEqual(settings.defaultProvider, .claude)
    draft.closed()
    XCTAssertNil(draft.switchFailure)
  }

  /// A second "agent controls opened" in the same showing (Shell, then Agent again) keeps the switch.
  func testTheSwitchHoldsForTheRestOfTheShowing() {
    let (draft, _) = makeDraft()
    draft.agentControlsOpened(readiness: claudeSignedOut)
    draft.startOnOtherProvider(now: claudeSignedOut, makeDefault: false)

    draft.agentControlsOpened(readiness: claudeSignedOut)

    XCTAssertEqual(draft.provider, .codex)
  }

  /// A model typed after the switch keeps both: the provider then stays on the next opening.
  func testAModelTypedAfterTheSwitchKeepsTheProvider() {
    let (draft, _) = makeDraft()
    draft.agentControlsOpened(readiness: claudeSignedOut)
    draft.startOnOtherProvider(now: claudeSignedOut, makeDefault: false)
    draft.model = "gpt-6-luna"
    draft.closed()

    draft.agentControlsOpened(readiness: claudeSignedOut)

    XCTAssertEqual(draft.provider, .codex)
    XCTAssertEqual(draft.model, "gpt-6-luna")
  }

  // MARK: Launch waits for the ask (review-ask MED b)

  /// ⟲ While the agent ask shows, the draft holds Launch — for every not-ready state; a shell never
  /// waits on it, and a quiet form does not hold it.
  func testTheAskHoldsLaunchForAnAgentOnly() {
    for state in [AccountReadiness.signedOut, .noSubscriptionSignIn, .notInstalled, .noAccount] {
      let (draft, _) = makeDraft()
      draft.launchKind = .agent
      draft.agentControlsOpened(readiness: readiness(claude: state, codex: .ready))
      XCTAssertTrue(draft.holdsLaunch, "\(state)")

      draft.launchKind = .shell
      XCTAssertFalse(draft.holdsLaunch, "a shell launches whatever the agent ask says")
    }

    let (quiet, _) = makeDraft()
    quiet.launchKind = .agent
    quiet.agentControlsOpened(readiness: readiness(claude: .unknown, codex: .ready))
    XCTAssertFalse(quiet.holdsLaunch)
  }

  /// Taking "Use Codex" frees Launch: Codex is ready.
  func testUseOtherFreesLaunch() {
    let (draft, _) = makeDraft()
    draft.launchKind = .agent
    draft.agentControlsOpened(readiness: claudeSignedOut)
    XCTAssertTrue(draft.holdsLaunch)

    draft.startOnOtherProvider(now: claudeSignedOut, makeDefault: false)

    XCTAssertFalse(draft.holdsLaunch)
  }

  // MARK: A shown "Use Codex" stays (R13)

  /// ⟲ Re-reporting the provider already shown, or a changed model default, does not decide again: a
  /// shown "Use Codex" stays after Codex signed out, until the form opens again.
  func testNoChangeOfProviderKeepsTheShownButton() {
    let (draft, settings) = makeDraft()
    draft.agentControlsOpened(readiness: claudeSignedOut)
    let now = readiness(claude: .signedOut, codex: .signedOut)
    draft.readinessChanged(now)

    draft.provider = .claude
    XCTAssertEqual(ask(draft)?.switchTo, .codex, "the picker reported the provider it shows")
    XCTAssertNil(settings.setModel("sonnet", for: .claude))
    XCTAssertEqual(ask(draft)?.switchTo, .codex, "a model default never moves the ask")
  }

  // MARK: Mid-view readings

  /// ⟲ Nothing asks mid-view: a reading that lands while the form shows changes nothing.
  func testAReadingWhileOpenNeverAddsAnAsk() {
    let (draft, _) = makeDraft()
    draft.agentControlsOpened(readiness: readiness(claude: .unknown, codex: .ready))

    draft.readinessChanged(claudeSignedOut)

    XCTAssertEqual(draft.providerStart, .quiet)
    XCTAssertEqual(draft.provider, .claude)
  }

  /// ⟲ R2: a refresh that reads Claude signed in withdraws the stale ask while the form shows.
  func testASignedInReadingWhileOpenWithdrawsTheAsk() {
    let (draft, _) = makeDraft()
    draft.agentControlsOpened(readiness: readiness(claude: .noSubscriptionSignIn, codex: .ready))

    draft.readinessChanged(readiness(claude: .ready, codex: .ready))

    XCTAssertEqual(draft.providerStart, .quiet)
  }

  // MARK: Refresh (R2)

  /// ⟲ R2: an opening that asks refreshes usage, once per showing; a quiet one does not.
  func testAnOpeningThatAsksRefreshesUsage() {
    let (draft, _) = makeDraft()

    draft.agentControlsOpened(readiness: readiness(claude: .ready, codex: .ready))
    XCTAssertEqual(refreshes, 0)
    draft.closed()

    draft.agentControlsOpened(readiness: readiness(claude: .noSubscriptionSignIn, codex: .ready))
    XCTAssertEqual(refreshes, 1)
    draft.agentControlsOpened(readiness: readiness(claude: .noSubscriptionSignIn, codex: .ready))
    XCTAssertEqual(refreshes, 1, "once per showing")
  }

  // MARK: Sign in

  /// ⟲ M1: Sign in names the form's account and does NOT refresh: a refresh before the login only moves
  /// the 30 s debounce window. The sign-in session's end reads the account instead.
  func testSignInNamesTheAccountWithoutRefreshing() {
    let (draft, _) = makeDraft()
    draft.agentControlsOpened(readiness: claudeSignedOut)
    draft.selection.picked(.work)
    refreshes = 0

    XCTAssertEqual(draft.signIn(), .claudeWork)
    XCTAssertEqual(refreshes, 0)
  }

  /// ⟲ Sign in only for the sign-in fix: an install or setup ask opens a page instead.
  func testSignInOnlyForTheSignInFix() {
    for state in [AccountReadiness.notInstalled, .noAccount] {
      let (draft, _) = makeDraft()
      draft.agentControlsOpened(readiness: readiness(claude: state, codex: .ready))
      XCTAssertNotNil(ask(draft), "\(state)")
      XCTAssertNil(draft.signIn(), "\(state)")
    }
  }

  /// Sign in offers nothing when the form is not asking for it.
  func testSignInWithoutAnAskDoesNothing() {
    let (draft, _) = makeDraft()
    draft.agentControlsOpened(readiness: readiness(claude: .ready, codex: .ready))

    XCTAssertNil(draft.signIn())
    XCTAssertEqual(refreshes, 0)
  }

  // MARK: Settings changes (M3)

  /// ⟲ M3: a Settings change to anything but the provider or model defaults leaves the switch and a
  /// typed model alone.
  func testAnUnrelatedSettingsChangeKeepsTheSwitchAndATypedModel() {
    let (draft, settings) = makeDraft()
    draft.agentControlsOpened(readiness: claudeSignedOut)
    draft.startOnOtherProvider(now: claudeSignedOut, makeDefault: false)
    settings.setShellProgram("bash")
    XCTAssertEqual(draft.provider, .codex, "the switch holds while the form shows")

    draft.model = "gpt-6-luna"
    draft.closed()
    settings.setShellProgram("fish")
    settings.launchKind = .shell

    XCTAssertEqual(draft.provider, .codex)
    XCTAssertEqual(draft.model, "gpt-6-luna")
  }

  /// ⟲ M3 / A8: a typed model keeps its provider when the default provider changes.
  func testATypedModelKeepsItsProviderWhenTheDefaultProviderChanges() {
    let (draft, settings) = makeDraft()
    draft.model = "sonnet"

    settings.defaultProvider = .codex

    XCTAssertEqual(draft.provider, .claude)
    XCTAssertEqual(draft.model, "sonnet")
  }

  // MARK: The account (L1)

  /// ⟲ L1: the account picked before a this-session-only switch comes back with the default provider.
  func testTheAccountPickedBeforeTheSwitchComesBack() {
    let (draft, _) = makeDraft()
    draft.selection.picked(.work)
    draft.agentControlsOpened(readiness: claudeSignedOut)
    draft.startOnOtherProvider(now: claudeSignedOut, makeDefault: false)
    XCTAssertEqual(draft.selection.workspace, .personal, "Codex has only a personal account here")
    draft.closed()

    draft.agentControlsOpened(readiness: claudeSignedOut)

    XCTAssertEqual(draft.provider, .claude)
    XCTAssertEqual(draft.selection.workspace, .work)
  }

  /// ⟲ R14 (review nit): after "Use Codex", the provider picker reporting the Codex it now shows is no
  /// pick. The switch stays for this session only: the next opening is back on Claude, with the
  /// account picked before the switch.
  func testThePickerReportingTheSwitchedProviderIsNoHandPick() {
    let (draft, settings) = makeDraft()
    draft.selection.picked(.work)
    draft.agentControlsOpened(readiness: claudeSignedOut)
    draft.startOnOtherProvider(now: claudeSignedOut, makeDefault: false)

    draft.provider = .codex
    draft.closed()
    draft.agentControlsOpened(readiness: claudeSignedOut)

    XCTAssertEqual(settings.defaultProvider, .claude)
    XCTAssertEqual(draft.provider, .claude, "the picker's report made Codex a hand pick")
    XCTAssertEqual(draft.selection.workspace, .work, "the picker's report dropped the account from before the switch")
  }
}
