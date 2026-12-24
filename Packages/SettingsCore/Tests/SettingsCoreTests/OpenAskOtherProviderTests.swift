import SessionAllocation
import SettingsCore
import XCTest

/// The other provider while a launch form's ask shows (R11, R13; first found as PP4's stale ask by
/// lane-pp6). In both forms, a reading that makes the other provider ready adds "Use <other>" to the
/// ask; a reading that makes it not ready leaves the button, and a click then says why it cannot switch
/// (never a silent no-op). The form never switches on its own, and nothing asks mid-view (A8).
@MainActor
final class OpenAskOtherProviderTests: XCTestCase {
  private func readiness(claude: AccountReadiness, codex: AccountReadiness) -> LaunchReadiness {
    LaunchReadiness(providers: ProviderReadiness(accounts: [.claudePersonal: claude, .codexPersonal: codex]))
  }

  private var claudeSignedOut: LaunchReadiness { readiness(claude: .signedOut, codex: .ready) }
  private var bothNotReady: LaunchReadiness { readiness(claude: .signedOut, codex: .noSubscriptionSignIn) }

  /// Claude is the default; each provider has a personal account.
  private func makeDraft() -> (NewSessionDraft, SettingsStore) {
    let settings = SettingsStore(defaults: MemoryDefaults())
    let draft = NewSessionDraft(
      settings: settings,
      selection: LaunchSelectionState(provider: settings.defaultProvider, workspace: .personal),
      accounts: NewSessionAccounts(seed: { _, _ in .personal }, suggestion: { _, _, _ in nil }))
    return (draft, settings)
  }

  private func ask(_ start: LaunchProviderStart) -> LaunchProviderAsk? {
    if case .ask(let ask) = start { return ask }
    return nil
  }

  // MARK: New Session

  /// ⟲ The open ask gains "Use Codex" once a reading shows Codex ready — and the form stays on Claude
  /// with its model and account until Chase takes it.
  func testTheOpenAskGainsUseCodexOnceCodexIsReady() throws {
    let (draft, _) = makeDraft()
    draft.agentControlsOpened(readiness: bothNotReady)
    XCTAssertNil(try XCTUnwrap(ask(draft.providerStart)).switchTo)
    let before = (draft.provider, draft.model, draft.selection)

    draft.readinessChanged(claudeSignedOut)

    let rebuilt = try XCTUnwrap(ask(draft.providerStart))
    XCTAssertEqual(rebuilt.message, "Claude is signed out.")
    XCTAssertEqual(rebuilt.switchTo, .codex)
    XCTAssertEqual(draft.provider, before.0, "never switches on its own")
    XCTAssertEqual(draft.model, before.1)
    XCTAssertEqual(draft.selection, before.2)
    XCTAssertEqual(draft.signIn(), .claudePersonal, "Sign in is still offered")

    draft.startOnOtherProvider(now: claudeSignedOut, makeDefault: false)
    XCTAssertEqual(draft.provider, .codex, "the new offer works")
  }

  /// ⟲ R11: a typed model gets the same gain — no hand-pick rule holds the switch back.
  func testAHandPicksAskGainsUseCodexToo() throws {
    let (draft, _) = makeDraft()
    draft.model = "sonnet"
    draft.agentControlsOpened(readiness: bothNotReady)

    draft.readinessChanged(claudeSignedOut)

    XCTAssertEqual(try XCTUnwrap(ask(draft.providerStart)).switchTo, .codex)
    draft.startOnOtherProvider(now: claudeSignedOut, makeDefault: false)
    XCTAssertEqual(draft.provider, .codex)
  }

  // MARK: The Agents… sheet

  /// ⟲ The sheet's open ask gains "Use Codex" once Codex is ready; the sheet stays on Claude until
  /// Chase takes it.
  func testTheSheetsOpenAskGainsUseCodexOnceCodexIsReady() throws {
    let settings = SettingsStore(defaults: MemoryDefaults())
    var pick = AgentSheetPick(provider: .claude, model: "opus")
    pick.opened(readiness: bothNotReady)

    pick.readinessChanged(claudeSignedOut)

    XCTAssertEqual(try XCTUnwrap(ask(pick.start)).switchTo, .codex)
    XCTAssertEqual(pick.provider, .claude)
    XCTAssertEqual(pick.model, "opus")
    XCTAssertEqual(pick.signInProvider, .claude)
    XCTAssertEqual(pick.startOnOther(now: claudeSignedOut, makeDefault: false, settings: settings), .codex)
  }

  /// ⟲ R13 in the sheet: Codex signed out after the sheet opened — the button stays, and a click says why.
  func testTheSheetsClickSaysWhyWhenCodexStoppedBeingReady() throws {
    let settings = SettingsStore(defaults: MemoryDefaults())
    var pick = AgentSheetPick(provider: .claude, model: "opus")
    pick.opened(readiness: claudeSignedOut)
    let now = readiness(claude: .signedOut, codex: .signedOut)
    pick.readinessChanged(now)
    XCTAssertEqual(try XCTUnwrap(ask(pick.start)).switchTo, .codex)

    XCTAssertNil(pick.startOnOther(now: now, makeDefault: true, settings: settings))

    XCTAssertEqual(pick.switchFailure, "Codex is signed out. This session stays on Claude.")
    XCTAssertEqual(pick.provider, .claude)
    XCTAssertEqual(settings.defaultProvider, .claude)
  }
}
