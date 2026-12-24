import XCTest

@testable import OrchestrationCore

/// PP2a item 1 (G5): the variables that bill an agent to API credit or send it to another endpoint.
final class BillingEnvironmentTests: XCTestCase {
  /// ⟲ Exactly the keys, the auth tokens and the base URLs — not the whole `ANTHROPIC_` / `OPENAI_`
  /// families, and no `CLAUDE_CODE_USE_*` switch (the `CLAUDE_CODE_` prefix already drops those).
  /// `CODEX_ACCESS_TOKEN` replaces Codex's file sign-in (PP0 item 7, case cx6).
  func testNamesAreExactlyTheKeysTheTokensAndTheBaseURLs() {
    XCTAssertEqual(
      BillingEnvironment.names,
      [
        "ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_BASE_URL",
        "OPENAI_API_KEY", "OPENAI_BASE_URL", "CODEX_API_KEY", "CODEX_ACCESS_TOKEN",
      ])
  }
}
