import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// S1 #9 — `SignalSupport`'s gates and the no-spend self-check (§3.11, A17, I13, PF7, Review Focus 4; Chase's
/// 2026-10-23 ruling: every Claude version CommandOS can read, `AnyClaudeVersionTests`).
final class SignalSupportTests: XCTestCase {
  private let support = SignalSupport()

  /// ⟲ Chase, 2026-10-23: Claude has no write list — every version CommandOS can read is written to
  /// (`AnyClaudeVersionTests`). The versions the re-checks probed (2.1.293, 2.1.295, 2.1.296, 2.1.300, 2.1.302, 2.1.303,
  /// 2.1.308) are written to as every other.
  func testEveryProbedClaudeVersionIsStillWrittenTo() {
    for version in ["2.1.293", "2.1.295", "2.1.296", "2.1.300", "2.1.302", "2.1.303", "2.1.308", "2.1.294", "2.1.309"] {
      XCTAssertEqual(support.writeGate(provider: .claude, version: version), .allowed, version)
    }
  }

  /// ⟲ V1k K10: Claude 2.1.303's team footer — the agent list's dot, the teammate's `@name` label — read as 2.1.302's
  /// at 120x40, 80x24 and 58x24 (`docs/evidence/v1k-claude-2-1-303-2026-10-18.md`), so `ClaudeViewReader` trusts its
  /// layout — and no version past it that was never probed.
  func testClaude2_1_303HasAProvenTeamLayout() {
    XCTAssertTrue(SignalSupport.isProvenLayout("2.1.303"))
    XCTAssertTrue(SignalSupport.isProvenLayout("2.1.303 (Claude Code)"))
    XCTAssertFalse(SignalSupport.isProvenLayout("2.1.304"))
  }

  /// ⟲ V1k K10, LOW-4: Claude 2.1.303 ran `TeammateIdle` and `SubagentStop` from `--settings` beside the other 11
  /// hooks and kept the fullscreen pin (`docs/evidence/v1k-claude-2-1-303-2026-10-18.md`), so its launches register
  /// the team's hooks — as every version from 2.1.302 on does (`AnyClaudeVersionTests`).
  func testClaude2_1_303TakesTheTeamHooks() {
    XCTAssertTrue(SignalSupport.takesTeamHooks("2.1.303"))
    XCTAssertTrue(SignalSupport.takesTeamHooks("2.1.303 (Claude Code)"))
    XCTAssertTrue(SignalSupport.takesTeamHooks("2.1.304"))
  }

  /// ⟲ V1k K10: Claude 2.1.308's team footer read as 2.1.303's at 120x40, 80x24 and 58x24, and it ran `TeammateIdle`
  /// and `SubagentStop` from `--settings` beside the other 11 hooks with the fullscreen pin (LOW-4,
  /// `docs/evidence/v1k-claude-2-1-308-2026-10-22.md`), so `ClaudeViewReader` trusts its layout and its launches
  /// register the team's hooks. No version past it that was never probed has a proven layout; every one takes the
  /// team's hooks (`AnyClaudeVersionTests`).
  func testClaude2_1_308HasAProvenTeamLayoutAndTakesTheTeamHooks() {
    XCTAssertTrue(SignalSupport.isProvenLayout("2.1.308"))
    XCTAssertTrue(SignalSupport.isProvenLayout("2.1.308 (Claude Code)"))
    XCTAssertTrue(SignalSupport.takesTeamHooks("2.1.308"))
    XCTAssertTrue(SignalSupport.takesTeamHooks("2.1.308 (Claude Code)"))
    for version in ["2.1.307", "2.1.309"] {
      XCTAssertFalse(SignalSupport.isProvenLayout(version), version)
      XCTAssertTrue(SignalSupport.takesTeamHooks(version), version)
    }
  }

  /// ⟲ lane-v310's V1k re-check: Claude 2.1.310 passed K1–K11 and the scroll-input rows Z1–Z9
  /// (`docs/evidence/v1k-claude-2-1-310-2026-10-23.md`), so its team footer layout and its scroll inputs are proven —
  /// and no version past it that was never probed.
  func testClaude2_1_310HasAProvenTeamLayoutAndScrollInputs() {
    for version in ["2.1.310", "2.1.310 (Claude Code)"] {
      XCTAssertTrue(SignalSupport.isProvenLayout(version), version)
      XCTAssertTrue(SignalSupport.isProvenScrollInputs(version), version)
      XCTAssertTrue(SignalSupport.takesTeamHooks(version), version)
    }
    XCTAssertFalse(SignalSupport.isProvenLayout("2.1.311"))
    XCTAssertFalse(SignalSupport.isProvenScrollInputs("2.1.311"))
  }

  /// ⟲ An unknown version is paused, not assumed.
  func testUnknownVersionIsPaused() {
    XCTAssertEqual(support.writeGate(provider: .claude, version: nil), .paused(.versionUnknown(.claude)))
    XCTAssertEqual(support.writeGate(provider: .claude, version: "unknown"), .paused(.versionUnknown(.claude)))
  }

  /// ⟲ A20: Codex writes are off until corc3's flag, whatever its version; once on, any version Corc can read.
  func testCodexWritesStayOffUntilTheirFlag() {
    XCTAssertEqual(support.writeGate(provider: .codex, version: "0.157.1"), .paused(.providerWritesOff(.codex)))
    let on = SignalSupport(isCodexWriteEnabled: true)
    XCTAssertEqual(on.writeGate(provider: .codex, version: "codex-cli 0.157.1"), .allowed)
    XCTAssertEqual(on.writeGate(provider: .codex, version: "0.999.0"), .allowed)
  }

  // MARK: Self-check

  /// A session on Claude 2.1.294 whose signals all still match C0: hooks, status line, transcript.
  private func passingClaudeSelfCheck() throws -> SignalSelfCheck {
    let reader = SignalSpoolReader(agent: testAgent, generation: 1, subscription: testAccount)
    var check = SignalSelfCheck(provider: .claude)
    for name in ["SessionStart", "UserPromptSubmit", "PreToolUse", "Stop"] {
      let line = ClaudeHookProjection.line(
        stdin: try Fixture.hookStdin(name), event: name, agent: testAgent, generation: 1, at: Clock.at(1))
      guard case .hook(let hook) = reader.read(line: line) else { throw Fixture.FixtureError.missing(name) }
      check = check.observing(hook)
    }
    let status = StatusLineProjection.line(
      stdin: try Fixture.lines("claude/statusline-stdin.jsonl")[1], agent: testAgent, generation: 1, at: Clock.at(2))
    guard case .statusLine(let sample) = reader.read(line: status) else { throw Fixture.FixtureError.missing("status") }
    check = check.observing(sample)
    for line in try Fixture.lines("claude/transcript-one-turn-sigterm.jsonl") {
      check = check.observing(ClaudeTranscriptParser.parse(line: line))
    }
    return check
  }

  /// ⟲ The self-check passes on C0-shaped signals, and an exact reading may rest on them.
  func testAPassingSelfCheckVouchesForAnExactReading() throws {
    let check = try passingClaudeSelfCheck()
    XCTAssertEqual(check.result, .passed)
    XCTAssertNil(check.exactReadCaveat)
  }

  /// ⟲ A hook that lost a field fails the self-check and names it.
  func testSelfCheckFailsOnAMissingHookField() throws {
    let reader = SignalSpoolReader(agent: nil, generation: 1, subscription: testAccount)
    let stdin = Data(#"{"hook_event_name":"Stop","session_id":"s","transcript_path":"/private/tmp/t.jsonl","prompt_id":"p","background_tasks":[]}"#.utf8)
    guard case .hook(let hook) = reader.read(
      line: ClaudeHookProjection.line(stdin: stdin, event: "Stop", agent: testAgent, generation: 1, at: Clock.at(1)))
    else { return XCTFail("not a hook") }
    XCTAssertEqual(
      try passingClaudeSelfCheck().observing(hook).result, .failed(["Claude's Stop hook data has no last_assistant_message."]))
  }

  /// ⟲ An unknown hook event or a malformed transcript record fails the self-check.
  func testSelfCheckFailsOnUnknownShapes() throws {
    let malformed = try passingClaudeSelfCheck().observing(ClaudeTranscriptParser.parse(line: Data("{oops".utf8)))
    XCTAssertEqual(malformed.result, .failed(["Claude's transcript: A transcript line is not JSON."]))
  }

  /// Until the first turn ends, the self-check is pending and says what it waits for.
  func testSelfCheckIsPendingUntilEnoughIsSeen() {
    guard case .pending(let waiting) = SignalSelfCheck(provider: .claude).result else { return XCTFail() }
    XCTAssertTrue(waiting.contains("a Stop hook"))
    XCTAssertTrue(waiting.contains("a status-line update with a window"))
    guard case .pending(let codexWaiting) = SignalSelfCheck(provider: .codex).result else { return XCTFail() }
    XCTAssertEqual(codexWaiting, ["a Codex turn start", "a Codex turn end", "a Codex token count"])
  }

  func testCLIVersionNormalizing() {
    XCTAssertEqual(CLIVersion.normalized("v2.1.293"), "2.1.293")
    XCTAssertEqual(CLIVersion.normalized("codex-cli 0.157.1"), "0.157.1")
    XCTAssertEqual(CLIVersion.normalized(" 2.1.293 (Claude Code)\n"), "2.1.293")
    XCTAssertNil(CLIVersion.normalized(""))
    XCTAssertNil(CLIVersion.normalized("unknown"))
  }

  /// ⟲ lane-anyver review LOW-6: only whole numbers joined by single dots, after an optional `v` or `V`, read as a
  /// version; anything else is none, never a guess.
  func testOnlyDigitsAndDotsReadAsAVersion() {
    XCTAssertEqual(CLIVersion.normalized("V2.1.400"), "2.1.400")
    XCTAssertEqual(CLIVersion.normalized("codex-cli 0.157.1"), "0.157.1")
    XCTAssertEqual(CLIVersion.normalized("2.1.310 (Claude Code)"), "2.1.310")
    XCTAssertEqual(CLIVersion.normalized("Claude Code 2.1.310"), "2.1.310")
    XCTAssertEqual(CLIVersion.normalized("version v2.1.310"), "2.1.310")
    // review-anyver delta LOW-D3: the first word that starts with a digit is the version word, or there is none.
    XCTAssertNil(CLIVersion.normalized("2.1.310-beta (built 1.2)"))
    XCTAssertNil(CLIVersion.normalized("v2 1.2.3"))
    for raw in ["2..302", "2.1.302.", ".2.1", "2", "2.1.310-beta", "2.1.+302", "v", "v2", "2.1.3O2", "２.1.302"] {
      XCTAssertNil(CLIVersion.normalized(raw), raw)
    }
  }
}
