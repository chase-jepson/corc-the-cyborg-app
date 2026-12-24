import XCTest
@testable import SessionAllocation

/// Provider parity PP4 #1 and #7: every account's readiness and each provider's, from the facts the app
/// gathers, plus the Debug-only override the headed and live checks use (they must never sign out or
/// edit Chase's real account folders).
final class ReadinessBoardTests: XCTestCase {
  private let signedIn = AccountReadinessFacts(isInstalled: true, hasAccountFolder: true, usage: .signedIn)
  private let missingFolder = AccountReadinessFacts(isInstalled: true, hasAccountFolder: false, usage: .unknown)
  private let usageOff = AccountReadinessFacts(isInstalled: true, hasAccountFolder: true, usage: .unknown)

  // MARK: Board

  /// Each account reads its own facts; each provider is its best account.
  func testAccountsAndProvidersFollowTheFacts() {
    let board = ReadinessBoard(facts: [
      .claudePersonal: signedIn, .claudeWork: missingFolder, .codexPersonal: missingFolder, .codexWork: missingFolder,
    ])

    XCTAssertEqual(board.accounts[.claudePersonal], .ready)
    XCTAssertEqual(board.accounts[.claudeWork], .noAccount)
    XCTAssertEqual(board.providers[.claude], .ready)
    XCTAssertEqual(board.providers[.codex], .noAccount, "a configured account with no folder is known not ready")
  }

  /// ⟲ A forced provider reads the forced state on every account and as a provider; the other provider
  /// keeps its facts.
  func testAForcedProviderOverridesItsAccountsOnly() {
    let board = ReadinessBoard(
      facts: [.claudePersonal: signedIn, .claudeWork: missingFolder, .codexPersonal: usageOff],
      forced: [.claude: .signedOut])

    XCTAssertEqual(board.accounts[.claudePersonal], .signedOut)
    XCTAssertEqual(board.accounts[.claudeWork], .signedOut)
    XCTAssertEqual(board.providers[.claude], .signedOut)
    XCTAssertEqual(board.accounts[.codexPersonal], .unknown)
    XCTAssertEqual(board.providers[.codex], .unknown)
  }

  /// A forced provider with no account facts still reads the forced state.
  func testAForcedProviderWithNoAccountsStillReadsForced() {
    let board = ReadinessBoard(facts: [:], forced: [.codex: .noSubscriptionSignIn])
    XCTAssertEqual(board.providers[.codex], .noSubscriptionSignIn)
    XCTAssertEqual(board.providers[.claude], .unknown)
  }

  // MARK: Override argument

  /// ⟲ The Debug override reads `--commandos-readiness provider=state[,provider=state]`.
  func testTheOverrideArgumentParsesWhenAllowed() {
    XCTAssertEqual(
      ReadinessOverride.parse(["CommandOS", "--commandos-readiness", "claude=signedOut"], isAllowed: true),
      [.claude: .signedOut])
    XCTAssertEqual(
      ReadinessOverride.parse(
        ["CommandOS", "--commandos-readiness", "claude=noSubscriptionSignIn,codex=ready"], isAllowed: true),
      [.claude: .noSubscriptionSignIn, .codex: .ready])
  }

  /// ⟲ A Release build passes `isAllowed: false` and gets no override, whatever the arguments say.
  func testTheOverrideIsIgnoredWhenNotAllowed() {
    XCTAssertEqual(
      ReadinessOverride.parse(["CommandOS", "--commandos-readiness", "claude=signedOut"], isAllowed: false), [:])
  }

  /// A malformed value forces nothing at all — never a half-applied override.
  func testAMalformedOverrideForcesNothing() {
    for value in ["claude", "claude=", "claude=asleep", "gemini=ready", "claude=ready,codex=asleep", ""] {
      XCTAssertEqual(
        ReadinessOverride.parse(["CommandOS", "--commandos-readiness", value], isAllowed: true), [:], value)
    }
    XCTAssertEqual(ReadinessOverride.parse(["CommandOS", "--commandos-readiness"], isAllowed: true), [:])
    XCTAssertEqual(ReadinessOverride.parse(["CommandOS"], isAllowed: true), [:])
  }

  /// ⟲ `--commandos-readiness-after 90` holds the forced states back for 90 seconds, so a headed check
  /// can start an agent while its provider is ready, let it exit, and then see its Relaunch ask (R23).
  /// Whole positive seconds only, and only where the override is allowed.
  func testTheOverrideDelayParsesWhenAllowed() {
    XCTAssertEqual(ReadinessOverride.delay(["CommandOS", "--commandos-readiness-after", "90"], isAllowed: true), 90)
    XCTAssertNil(ReadinessOverride.delay(["CommandOS", "--commandos-readiness-after", "90"], isAllowed: false))
    for value in ["0", "-5", "1.5", "soon", ""] {
      XCTAssertNil(ReadinessOverride.delay(["CommandOS", "--commandos-readiness-after", value], isAllowed: true), value)
    }
    XCTAssertNil(ReadinessOverride.delay(["CommandOS", "--commandos-readiness-after"], isAllowed: true))
    XCTAssertNil(ReadinessOverride.delay(["CommandOS"], isAllowed: true))
  }

  /// ⟲ corc LOW-2: with no delay the forced states apply from the very first read — the start is in the
  /// distant past, so a clock read before or after it cannot matter; with one they apply that many
  /// seconds after the first read.
  func testTheOverrideStartsAtOnceWithNoDelay() {
    let firstRead = Date(timeIntervalSinceReferenceDate: 1_000)
    let start = ReadinessOverride.start(delay: nil, firstRead: firstRead)
    XCTAssertLessThanOrEqual(start, firstRead.addingTimeInterval(-1), "the first read is not forced")
    XCTAssertEqual(ReadinessOverride.start(delay: 90, firstRead: firstRead), firstRead.addingTimeInterval(90))
  }
}
