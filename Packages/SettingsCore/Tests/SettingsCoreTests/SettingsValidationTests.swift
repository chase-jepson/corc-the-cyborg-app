import SettingsCore
import XCTest

/// A9 — what the Settings fields accept. The shell program is a program name only: the launch bar's
/// Command field takes no arguments and no path. Model names only need to be non-empty; a Codex name
/// that is not a full slug gets a soft warning, never a block.
final class SettingsValidationTests: XCTestCase {
  func testShellProgramAcceptsAPlainProgramName() {
    XCTAssertEqual(try ShellProgramRule.validate("zsh").get(), "zsh")
    XCTAssertEqual(try ShellProgramRule.validate("fish").get(), "fish")
  }

  func testShellProgramTrimsSurroundingWhitespace() {
    XCTAssertEqual(try ShellProgramRule.validate("  bash\n").get(), "bash")
  }

  func testShellProgramRefusesEmpty() {
    XCTAssertEqual(problem(ShellProgramRule.validate("")), .empty)
    XCTAssertEqual(problem(ShellProgramRule.validate("   ")), .empty)
  }

  func testShellProgramRefusesArguments() {
    XCTAssertEqual(problem(ShellProgramRule.validate("zsh -l")), .containsWhitespace)
    XCTAssertEqual(problem(ShellProgramRule.validate("zsh\t-l")), .containsWhitespace)
  }

  func testShellProgramRefusesAPath() {
    XCTAssertEqual(problem(ShellProgramRule.validate("/bin/zsh")), .containsSlash)
    XCTAssertEqual(problem(ShellProgramRule.validate("bin/zsh")), .containsSlash)
  }

  func testModelNameMustNotBeEmpty() {
    XCTAssertEqual(try ModelNameRule.validate(" sonnet ").get(), "sonnet")
    XCTAssertEqual(problem(ModelNameRule.validate("")), .empty)
    XCTAssertEqual(problem(ModelNameRule.validate(" \n")), .empty)
  }

  func testCodexFullSlugsDoNotWarn() {
    for slug in ["gpt-6-sol", "gpt-6-luna", "gpt-5.6-terra", "gpt-5.5", "codex-auto-review"] {
      XCTAssertTrue(CodexModelName.looksLikeFullSlug(slug), slug)
    }
  }

  // A ChatGPT-account Codex refuses bare names like `sol` (400 "not supported").
  func testCodexBareNamesWarn() {
    for name in ["sol", "luna", "gpt", "-sol", "sol-", "", "gpt 6 sol"] {
      XCTAssertFalse(CodexModelName.looksLikeFullSlug(name), name)
    }
  }

  // A11: haiku / sonnet / opus, or free text.
  func testClaudePresetsAreHaikuSonnetOpus() {
    XCTAssertEqual(ClaudeModelPreset.allCases.map(\.rawValue), ["haiku", "sonnet", "opus"])
  }

  private func problem<Problem: Error & Equatable>(_ result: Result<String, Problem>) -> Problem? {
    if case .failure(let problem) = result { return problem }
    return nil
  }
}
