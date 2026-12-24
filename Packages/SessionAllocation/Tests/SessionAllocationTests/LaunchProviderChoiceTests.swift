import XCTest
@testable import SessionAllocation

/// Chase's rulings R11 and R12 (2026-10-02), over PP4's ask. When the form's provider is KNOWN not
/// ready — the default pick and a hand pick alike — the form shows ONE ask. Its primary action is the
/// fix that provider needs, named for its state. Its secondary action is "Use <other>", only while the
/// other provider is ready and not known to be at its usage limit. `unknown` never asks; readiness never
/// switches the provider.
final class LaunchProviderChoiceTests: XCTestCase {
  private func start(
    _ provider: Provider = .claude, claude: AccountReadiness, codex: AccountReadiness, atLimit: Set<Provider> = []
  ) -> LaunchProviderStart {
    LaunchProviderChoice.start(provider: provider, readiness: facts(claude: claude, codex: codex, atLimit: atLimit))
  }

  private func facts(
    claude: AccountReadiness, codex: AccountReadiness, atLimit: Set<Provider> = []
  ) -> LaunchReadiness {
    LaunchReadiness(
      providers: ProviderReadiness(accounts: [.claudePersonal: claude, .codexPersonal: codex]), atLimit: atLimit)
  }

  private func ask(_ start: LaunchProviderStart, file: StaticString = #filePath, line: UInt = #line) throws
    -> LaunchProviderAsk
  {
    guard case .ask(let ask) = start else {
      XCTFail("expected an ask, got \(start)", file: file, line: line)
      throw XCTSkip("no ask")
    }
    return ask
  }

  private let notReady: [AccountReadiness] = [.notInstalled, .noAccount, .signedOut, .noSubscriptionSignIn]

  // MARK: Nothing to ask

  /// ⟲ A ready or unknown provider says nothing, whatever the other one is: no false prompts.
  func testReadyOrUnknownNeverAsks() {
    for claude in [AccountReadiness.ready, .unknown] {
      for codex in AccountReadiness.allCases {
        XCTAssertEqual(start(claude: claude, codex: codex), .quiet, "\(claude) / \(codex)")
        XCTAssertEqual(start(claude: claude, codex: codex, atLimit: [.claude, .codex]), .quiet)
      }
    }
  }

  // MARK: The primary action: the fix, named for the state

  /// ⟲ Each not-ready state gets its own fix, title and line.
  func testEachStateGetsTheFixItNeeds() throws {
    let expected: [AccountReadiness: (LaunchProviderFix, String, String, String)] = [
      .signedOut: (.signIn, "Claude is signed out.", "Sign In to Claude…", "Run Claude's own sign-in in a new session"),
      .noSubscriptionSignIn: (
        .signIn, "Claude isn't signed in to a plan.", "Sign In to Claude…", "Run Claude's own sign-in in a new session"
      ),
      .notInstalled: (
        .install, "Claude isn't installed. Restart Corc after you install it.", "Install Claude…",
        "Open Claude's install page in your browser"
      ),
      .noAccount: (
        .setUp, "No Claude account on this Mac. Restart Corc after you set one up.", "Set Up Claude…",
        "Open Claude's setup page in your browser"
      ),
    ]
    for claude in notReady {
      let asked = try ask(start(claude: claude, codex: .ready))
      let (fix, message, title, help) = try XCTUnwrap(expected[claude])
      XCTAssertEqual(asked.provider, .claude)
      XCTAssertEqual(asked.readiness, claude)
      XCTAssertEqual(asked.fix, fix, "\(claude)")
      XCTAssertEqual(asked.message, message)
      XCTAssertEqual(asked.fixTitle, title)
      XCTAssertEqual(asked.fixHelp, help)
    }
  }

  /// No readiness state means "out of date", so there is no update fix (R11: "Update" only for a real
  /// state that needs it).
  func testThereIsNoUpdateFix() {
    XCTAssertEqual(LaunchProviderFix.allCases, [.signIn, .install, .setUp])
  }

  // MARK: The secondary action: Use <other>

  /// ⟲ R11: "Use Codex" only while Codex is READY — an unknown or not-ready Codex is never offered.
  func testUseOtherOnlyWhileTheOtherIsReady() throws {
    for claude in notReady {
      for codex in AccountReadiness.allCases {
        let asked = try ask(start(claude: claude, codex: codex))
        XCTAssertEqual(asked.switchTo, codex == .ready ? .codex : nil, "\(claude) / \(codex)")
      }
    }
  }

  /// ⟲ R12: a ready other provider at its usage limit is not offered; the form's own limit does not
  /// matter.
  func testAnOtherProviderAtItsLimitIsNotOffered() throws {
    XCTAssertNil(try ask(start(claude: .signedOut, codex: .ready, atLimit: [.codex])).switchTo)
    XCTAssertEqual(try ask(start(claude: .signedOut, codex: .ready, atLimit: [.claude])).switchTo, .codex)
  }

  /// ⟲ The secondary button and its checkbox name the other provider (R11, R14); neither shows without it.
  func testTheSecondaryActionNamesTheOtherProvider() throws {
    let offered = try ask(start(claude: .signedOut, codex: .ready))
    XCTAssertEqual(offered.switchTitle, "Use Codex")
    XCTAssertEqual(offered.makeDefaultTitle(currentDefault: .claude), "Make Codex my default")

    let alone = try ask(start(claude: .signedOut, codex: .signedOut))
    XCTAssertNil(alone.switchTitle)
    XCTAssertNil(alone.makeDefaultTitle(currentDefault: .claude))
  }

  /// ⟲ A hand pick of Claude while Codex is already the default offers "Use Codex" with no checkbox:
  /// there is nothing to make the default.
  func testNoCheckboxWhenTheOtherProviderIsAlreadyTheDefault() throws {
    let asked = try ask(start(claude: .signedOut, codex: .ready))
    XCTAssertEqual(asked.switchTitle, "Use Codex")
    XCTAssertNil(asked.makeDefaultTitle(currentDefault: .codex))
  }

  /// ⟲ Symmetric: Codex not ready asks to fix Codex, and offers "Use Claude".
  func testCodexNotReadyOffersUseClaude() throws {
    let asked = try ask(start(.codex, claude: .ready, codex: .signedOut))
    XCTAssertEqual(asked.provider, .codex)
    XCTAssertEqual(asked.message, "Codex is signed out.")
    XCTAssertEqual(asked.fixTitle, "Sign In to Codex…")
    XCTAssertEqual(asked.switchTitle, "Use Claude")
    XCTAssertEqual(asked.makeDefaultTitle(currentDefault: .codex), "Make Claude my default")
    XCTAssertEqual(try ask(start(.codex, claude: .ready, codex: .notInstalled)).fixTitle, "Install Codex…")
  }

  // MARK: R13: the click checks again

  /// ⟲ R13: a click that finds the other provider now known not ready, or at its limit, says why.
  func testAClickOnUseOtherSaysWhyItCannotSwitch() throws {
    let asked = try ask(start(claude: .signedOut, codex: .ready))

    XCTAssertEqual(
      asked.switchBlockedReason(now: facts(claude: .signedOut, codex: .signedOut)),
      "Codex is signed out. This session stays on Claude.")
    XCTAssertEqual(
      asked.switchBlockedReason(now: facts(claude: .signedOut, codex: .noSubscriptionSignIn)),
      "Codex isn't signed in to a plan. This session stays on Claude.")
    XCTAssertEqual(
      asked.switchBlockedReason(now: facts(claude: .signedOut, codex: .ready, atLimit: [.codex])),
      "Codex is at its usage limit. This session stays on Claude.")
  }

  /// ⟲ Only what is known blocks a click: a ready or unknown other provider switches.
  func testAClickOnUseOtherIsBlockedOnlyByWhatIsKnown() throws {
    let asked = try ask(start(claude: .signedOut, codex: .ready))

    XCTAssertNil(asked.switchBlockedReason(now: facts(claude: .signedOut, codex: .ready)))
    XCTAssertNil(asked.switchBlockedReason(now: facts(claude: .signedOut, codex: .unknown)))
    XCTAssertNil(asked.switchBlockedReason(now: facts(claude: .signedOut, codex: .ready, atLimit: [.claude])))
  }
}
