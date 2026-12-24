import SessionAllocation
import SettingsCore
import XCTest

/// Provider parity PP4 #4, review L3, and Chase's rulings R11–R14 (2026-10-02): the Agents… sheet's
/// provider and model, and what it asks about the provider. The sheet starts on the Settings defaults
/// each time it opens; a hand pick gets the same ask as the default.
@MainActor
final class AgentSheetPickTests: XCTestCase {
  private let defaultModels: [Provider: String] = [.claude: "opus", .codex: "gpt-6-sol"]
  private var defaultModel: (Provider) -> String { { [defaultModels] in defaultModels[$0] ?? "?" } }

  private func readiness(claude: AccountReadiness, codex: AccountReadiness) -> LaunchReadiness {
    LaunchReadiness(providers: ProviderReadiness(accounts: [.claudePersonal: claude, .codexPersonal: codex]))
  }

  private func opened(claude: AccountReadiness = .signedOut, codex: AccountReadiness = .ready) -> AgentSheetPick {
    var pick = AgentSheetPick(provider: .claude, model: "opus")
    pick.opened(readiness: readiness(claude: claude, codex: codex))
    return pick
  }

  private func ask(_ pick: AgentSheetPick) -> LaunchProviderAsk? {
    if case .ask(let ask) = pick.start { return ask }
    return nil
  }

  /// ⟲ The sheet opening asks once and reports the ask (it refreshes usage).
  func testOpeningAsksOnce() throws {
    var pick = AgentSheetPick(provider: .claude, model: "opus")
    XCTAssertTrue(pick.opened(readiness: readiness(claude: .signedOut, codex: .ready)))
    XCTAssertEqual(try XCTUnwrap(ask(pick)).switchTo, .codex)
    XCTAssertFalse(pick.opened(readiness: readiness(claude: .signedOut, codex: .ready)), "once per sheet")
  }

  /// ⟲ L3: picking the provider already shown is no pick at all.
  func testPickingTheSameProviderIsNotAPick() throws {
    var pick = opened()

    XCTAssertFalse(pick.pickProvider(.claude, defaultModel: defaultModel))

    XCTAssertEqual(try XCTUnwrap(ask(pick)).switchTo, .codex)
  }

  /// ⟲ R11: picking another provider takes its default model, and picking back gets the same ask as
  /// the default — with "Use Codex".
  func testPickingBackGetsTheSameAsk() throws {
    var pick = opened()

    XCTAssertTrue(pick.pickProvider(.codex, defaultModel: defaultModel))
    XCTAssertEqual(pick.model, "gpt-6-sol")
    XCTAssertEqual(pick.start, .quiet)

    XCTAssertTrue(pick.pickProvider(.claude, defaultModel: defaultModel))
    XCTAssertEqual(pick.model, "opus")
    XCTAssertEqual(try XCTUnwrap(ask(pick)).switchTo, .codex)
  }

  /// ⟲ R11: a typed model leaves the ask as it is.
  func testATypedModelKeepsTheAsk() throws {
    var pick = opened()
    let before = pick.start

    pick.typeModel("sonnet")

    XCTAssertEqual(pick.model, "sonnet")
    XCTAssertEqual(pick.start, before)
  }

  /// ⟲ "Use Codex": the other provider with its default model, then quiet; the default stays (R14
  /// unchecked).
  func testUseOtherTakesTheOtherProviderAndItsDefaultModel() {
    let settings = SettingsStore(defaults: MemoryDefaults())
    var pick = opened()

    XCTAssertEqual(
      pick.startOnOther(now: readiness(claude: .signedOut, codex: .ready), makeDefault: false, settings: settings),
      .codex)
    XCTAssertEqual(pick.provider, .codex)
    XCTAssertEqual(pick.model, settings.model(for: .codex))
    XCTAssertEqual(pick.start, .quiet)
    XCTAssertEqual(settings.defaultProvider, .claude)
  }

  /// ⟲ R14 checked: "Use Codex" also makes Codex the Settings default.
  func testMakeDefaultChangesTheSettingsDefault() {
    let settings = SettingsStore(defaults: MemoryDefaults())
    var pick = opened()

    _ = pick.startOnOther(now: readiness(claude: .signedOut, codex: .ready), makeDefault: true, settings: settings)

    XCTAssertEqual(settings.defaultProvider, .codex)
  }

  /// No "Use Codex" offered, no switch: Codex is not ready.
  func testNoSwitchWithoutTheOffer() {
    let settings = SettingsStore(defaults: MemoryDefaults())
    var pick = opened(codex: .signedOut)

    XCTAssertNil(pick.startOnOther(now: readiness(claude: .signedOut, codex: .ready), makeDefault: true, settings: settings))
    XCTAssertEqual(pick.provider, .claude)
    XCTAssertEqual(settings.defaultProvider, .claude)
  }

  /// ⟲ Sign in only for the sign-in fix.
  func testSignInOnlyForTheSignInFix() {
    XCTAssertEqual(opened().signInProvider, .claude)
    XCTAssertNil(opened(claude: .notInstalled).signInProvider)
    XCTAssertNil(opened(claude: .noAccount).signInProvider)
    XCTAssertNil(opened(claude: .ready).signInProvider)
  }

  /// ⟲ The ask holds Launch Agent (review-ask MED b); a ready or switched sheet does not.
  func testTheAskHoldsLaunchAgent() {
    let settings = SettingsStore(defaults: MemoryDefaults())
    XCTAssertTrue(opened().holdsLaunch)
    XCTAssertTrue(opened(claude: .notInstalled).holdsLaunch)
    XCTAssertFalse(opened(claude: .ready).holdsLaunch)

    var switched = opened()
    _ = switched.startOnOther(now: readiness(claude: .signedOut, codex: .ready), makeDefault: false, settings: settings)
    XCTAssertFalse(switched.holdsLaunch)
  }

  /// ⟲ A reading while open only withdraws (R2) — it never adds an ask.
  func testAReadingWhileOpenOnlyWithdraws() {
    var quiet = opened(claude: .unknown)
    quiet.readinessChanged(readiness(claude: .signedOut, codex: .ready))
    XCTAssertEqual(quiet.start, .quiet)

    var asking = opened()
    asking.readinessChanged(readiness(claude: .ready, codex: .ready))
    XCTAssertEqual(asking.start, .quiet)
  }
}
