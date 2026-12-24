import XCTest
import SessionAllocation
@testable import OrchestrationCore

/// PP4 #1 and corc finding R3: readiness facts come from every account CommandOS LOOKS FOR, not only
/// the accounts it found. `AgentToolchain.accounts` drops a missing folder, so a deleted `~/.codex`
/// read "unknown" and was offered as a switch target; it must read `noAccount`.
final class AgentReadinessFactsTests: XCTestCase {
  private let everyAccount: [Subscription] = [.claudePersonal, .claudeWork, .codexPersonal, .codexWork]

  /// Claude Personal only, and Codex installed with no account folder at all.
  private let toolchain = AgentToolchain(
    claudeExecutablePath: "/private/tmp/fixtures/claude",
    claudeConfigDirByWorkspace: [.personal: "/private/tmp/fixtures/claude-personal"],
    codexExecutablePath: "/private/tmp/fixtures/codex",
    codexHomeByWorkspace: [:])

  private func facts(
    _ toolchain: AgentToolchain, usage: @escaping (Subscription) -> SignInSignal = { _ in .unknown }
  ) -> [Subscription: AccountReadinessFacts] {
    toolchain.readinessFacts(lookedFor: everyAccount, usage: usage, signInCheck: { _ in .unknown })
  }

  /// ⟲ R3: an account looked for whose folder is missing is listed, with no folder.
  func testAnAccountWithAMissingFolderIsListedWithNoFolder() {
    let facts = facts(toolchain)

    XCTAssertEqual(Set(facts.keys), Set(everyAccount))
    XCTAssertEqual(facts[.codexPersonal]?.hasAccountFolder, false)
    XCTAssertEqual(facts[.claudeWork]?.hasAccountFolder, false)
    XCTAssertEqual(facts[.claudePersonal]?.hasAccountFolder, true)
  }

  /// ⟲ R3, end to end: a provider whose folders are all gone reads `noAccount`, so the ask never offers
  /// it as the other provider.
  func testAProviderWithNoFolderIsNeverOfferedAsTheSwitch() {
    let board = ReadinessBoard(facts: facts(toolchain) { $0 == .claudePersonal ? .noSubscriptionSignIn : .unknown })

    XCTAssertEqual(board.providers[.codex], .noAccount)
    guard case .ask(let ask) = LaunchProviderChoice.start(provider: .claude, readiness: LaunchReadiness(providers: board.providers))
    else { return XCTFail("Claude is not signed in to a plan: the form asks") }
    XCTAssertNil(ask.switchTo)
  }

  /// A missing binary reads as not installed on every account of that provider.
  func testAMissingBinaryIsNotInstalled() {
    let noCodex = AgentToolchain(
      claudeExecutablePath: "/private/tmp/fixtures/claude",
      claudeConfigDirByWorkspace: [.personal: "/private/tmp/fixtures/claude-personal"],
      codexExecutablePath: "",
      codexHomeByWorkspace: [.personal: "/private/tmp/fixtures/codex-personal"])

    let facts = facts(noCodex)

    XCTAssertEqual(facts[.codexPersonal]?.isInstalled, false)
    XCTAssertEqual(facts[.codexPersonal]?.hasAccountFolder, true)
    XCTAssertEqual(facts[.claudePersonal]?.isInstalled, true)
  }

  /// Each account gets its own usage and sign-in signals.
  func testEachAccountGetsItsOwnSignals() {
    let facts = toolchain.readinessFacts(
      lookedFor: everyAccount, usage: { $0 == .claudePersonal ? .signedIn : .unknown },
      signInCheck: { $0 == .claudePersonal ? .signedOut : .unknown })

    XCTAssertEqual(facts[.claudePersonal]?.usage, .signedIn)
    XCTAssertEqual(facts[.claudePersonal]?.signInCheck, .signedOut)
    XCTAssertEqual(facts[.claudeWork]?.usage, .unknown)
  }

  /// ⟲ review-pp5 LOW-1: each account gets the time of each answer, so the newer one can count.
  func testEachAccountGetsTheTimeOfEachAnswer() {
    let usageAt = Date(timeIntervalSince1970: 1_790_000_060)
    let checkAt = Date(timeIntervalSince1970: 1_790_000_000)
    let facts = toolchain.readinessFacts(
      lookedFor: everyAccount, usage: { _ in .signedIn },
      usageAt: { $0 == .claudePersonal ? usageAt : nil }, signInCheck: { _ in .signedOut },
      signInCheckAt: { $0 == .claudePersonal ? checkAt : nil })

    XCTAssertEqual(facts[.claudePersonal]?.usageAt, usageAt)
    XCTAssertEqual(facts[.claudePersonal]?.signInCheckAt, checkAt)
    XCTAssertNil(facts[.claudeWork]?.usageAt)
    XCTAssertNil(facts[.claudeWork]?.signInCheckAt)
  }
}
