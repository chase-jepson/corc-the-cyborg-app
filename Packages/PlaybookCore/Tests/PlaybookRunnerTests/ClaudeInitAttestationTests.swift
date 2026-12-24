import Foundation
import OrchestrationCore
import PlaybookCore
import PlaybookRunner
import XCTest

/// PB2a issue 5 (plan A2, C5, O3): the init attestation, checked against PB0's real init events.
final class ClaudeInitAttestationTests: XCTestCase {
  private func check(_ event: [String: Any]) throws -> [ClaudeInitMismatch] {
    ClaudeInitAttestation.check(event, against: try PB0Evidence.pinnedExpectation())
  }

  private func pinned(_ change: (inout [String: Any]) -> Void) throws -> [String: Any] {
    var event = try PB0Evidence.pinnedInit()
    change(&event)
    return event
  }

  /// Real data: the init of PB0's pinned run (C1) passes — two built-in plugins included.
  func testPB0sPinnedInitPasses() throws {
    XCTAssertEqual(try check(try PB0Evidence.pinnedInit()), [])
  }

  /// Real data: PB0's control run (no `--restricted`, dummy key left in) fails on its four
  /// installed plugins and its API key source.
  func testPB0sUnrestrictedControlFails() throws {
    XCTAssertEqual(
      try check(try PB0Evidence.unrestrictedInit()),
      [.plugins(["codex", "superpowers", "swift-lsp", "ecc"]), .apiKeySource("ANTHROPIC_API_KEY")])
  }

  /// ⟲ An extra tool (Bash, Write, WebFetch …) is a mismatch.
  func testAnExtraToolIsAMismatch() throws {
    let event = try pinned { $0["tools"] = ["Glob", "Grep", "Read", "Bash"] }
    XCTAssertEqual(try check(event), [.tools(["Bash"])])
    XCTAssertEqual(try check(try pinned { $0["tools"] = ["Glob"] }), [], "fewer tools is still inside the set")
  }

  /// ⟲ Any MCP server is a mismatch.
  func testAnMCPServerIsAMismatch() throws {
    let event = try pinned { $0["mcp_servers"] = [["name": "node_repl", "status": "connected"]] }
    XCTAssertEqual(try check(event), [.mcpServers(["node_repl"])])
  }

  /// ⟲ O3: only CLI built-ins may load — `path` "builtin" AND `source` ending "@builtin".
  func testAPluginThatIsNotABuiltinIsAMismatch() throws {
    let installed: [String: Any] = [
      "name": "swift-lsp", "path": "~/.claude/plugins/cache/x/swift-lsp/1.0.0", "source": "swift-lsp@x",
    ]
    let builtinPathForeignSource: [String: Any] = ["name": "sneaky", "path": "builtin", "source": "sneaky@market"]
    let event = try pinned { event in
      event["plugins"] = (event["plugins"] as? [Any] ?? []) + [installed, builtinPathForeignSource]
    }
    XCTAssertEqual(try check(event), [.plugins(["swift-lsp", "sneaky"])])
  }

  /// ⟲ Any permission mode but dontAsk is a mismatch.
  func testAnotherPermissionModeIsAMismatch() throws {
    for mode in ["default", "acceptEdits", "bypassPermissions", "plan"] {
      XCTAssertEqual(try check(try pinned { $0["permissionMode"] = mode }), [.permissionMode(mode)], mode)
    }
  }

  /// ⟲ A4: an API key in play is a mismatch.
  func testAnAPIKeySourceOtherThanNoneIsAMismatch() throws {
    XCTAssertEqual(
      try check(try pinned { $0["apiKeySource"] = "ANTHROPIC_API_KEY" }), [.apiKeySource("ANTHROPIC_API_KEY")])
  }

  /// ⟲ Another model than the one asked for is a mismatch.
  func testAnotherModelIsAMismatch() throws {
    XCTAssertEqual(
      try check(try pinned { $0["model"] = "claude-sonnet-5-5" }),
      [.model(requested: "haiku", reported: "claude-sonnet-5-5")])
  }

  /// ⟲ QA4 MED-1: a name the CLI echoed back unresolved (it knows no such model) says so, and never
  /// names the model twice ("qa-no-such-model (asked for qa-no-such-model)"); another model that came
  /// back still shows what came back and what was asked.
  func testAModelMismatchSaysWhatTheCLIReported() {
    let echoed = ClaudeInitMismatch.model(requested: "qa-no-such-model", reported: "qa-no-such-model")
    XCTAssertEqual(echoed.description, "model qa-no-such-model, a name it did not recognize")
    XCTAssertEqual(
      ClaudeStreamViolation.initMismatch([echoed]).message,
      "the CLI started with model qa-no-such-model, a name it did not recognize")
    XCTAssertEqual(
      ClaudeInitMismatch.model(requested: "QA-Model", reported: "qa-model").description,
      "model qa-model, a name it did not recognize", "Claude lowercases what it reports")
    XCTAssertEqual(
      ClaudeInitMismatch.model(requested: "haiku", reported: "claude-sonnet-5-5").description,
      "model claude-sonnet-5-5 (asked for haiku)")
  }

  /// ⟲ A version outside the pinned minors is a mismatch, even when `--version` said otherwise
  /// (an update between the version read and the run).
  func testAVersionOutsideThePinnedMinorsIsAMismatch() throws {
    XCTAssertEqual(try check(try pinned { $0["claude_code_version"] = "2.2.0" }), [.version("2.2.0")])
    XCTAssertEqual(try check(try pinned { $0["claude_code_version"] = "2.1.999" }), [])
  }

  /// ⟲ A missing or reshaped field fails closed.
  func testMissingFieldsFailClosed() throws {
    let event = try pinned { event in
      for key in ["tools", "mcp_servers", "plugins", "permissionMode", "apiKeySource", "model", "claude_code_version"] {
        event[key] = nil
      }
    }
    XCTAssertEqual(try check(event), [
      .tools(["missing"]), .mcpServers(["missing"]), .plugins(["missing"]), .permissionMode("missing"),
      .apiKeySource("missing"), .model(requested: "haiku", reported: "missing"), .version("missing"),
    ])
    XCTAssertEqual(try check(try pinned { $0["cwd"] = nil }), [.workingDirectory("missing")])
    XCTAssertEqual(try check(try pinned { $0["mcp_servers"] = "none" }), [.mcpServers(["missing"])])
  }

  /// ⟲ LOW-4: the init must report the copy (the `--restricted` root) as its working folder.
  func testAnotherWorkingFolderIsAMismatch() throws {
    let elsewhere = "/private/tmp/commandos-test/main-repo"
    XCTAssertEqual(try check(try pinned { $0["cwd"] = elsewhere }), [.workingDirectory(elsewhere)])
  }

  /// ⟲ Chase 2026-10-01 (plan §11 Q2): a new playbook runs Opus, and what an Opus run reports attests.
  /// A starter's `model: default` takes the real path — resolved model, pinned argv, init expectation —
  /// and PB0's recorded pinned init with an Opus model passes. A mismatch here would read as a fence
  /// breach and pause every default playbook. `claude-opus-5-5` is the Opus id live runs printed
  /// (`opus[1M]` → `claude-opus-5-5[1m]`); no plain-`opus` init is recorded yet, so the live alias test
  /// asks for the audit default too.
  func testANewPlaybooksDefaultModelAttestsAgainstAnOpusInit() throws {
    let starter = try XCTUnwrap(try StarterPlaybooks.bundled().first)
    let playbook = try PlaybookParser.parse(id: starter.id, contents: starter.contents)
    XCTAssertEqual(playbook.model, .auditDefault)
    let home = "/private/tmp/commandos-test/home/.claude"
    let command = try AuditCommandBuilder.make(
      AuditCommandRequest(
        account: AgentAccount(
          subscription: .claudePersonal, executablePath: "/private/tmp/commandos-test/bin/claude", configHome: home),
        defaultClaudeConfigHome: home, reportedVersion: "2.1.286 (Claude Code)", model: playbook.resolvedModel,
        launchDirectory: URL(fileURLWithPath: try PB0Evidence.pinnedInitFolder(), isDirectory: true),
        prompt: Data("Audit this copy.".utf8), timeLimit: 1_800,
        baseEnvironment: ["HOME": "/private/tmp/commandos-test/home", "PATH": "/usr/bin:/bin"],
        environmentTag: UUID().uuidString),
      directoryExists: { _ in true }, realPath: { $0 })
    guard case .claudeInit(let expectation) = command.attestation else { return XCTFail("no init check") }
    let model = try XCTUnwrap(command.arguments.firstIndex(of: "--model")) + 1
    XCTAssertEqual(command.arguments[model], "opus")

    XCTAssertEqual(ClaudeInitAttestation.check(try pinned { $0["model"] = "claude-opus-5-5" }, against: expectation), [])
    XCTAssertEqual(
      ClaudeInitAttestation.check(try pinned { $0["model"] = "claude-sonnet-5-5" }, against: expectation),
      [.model(requested: "opus", reported: "claude-sonnet-5-5")])
  }

  /// ⟲ MED-1 (live): a name without `claude-` is a family alias, and a `[…]` suffix must match on both
  /// sides. `fable` → claude-fable-5-1 and `opus[1m]` → claude-opus-5-5[1m] were false breaches.
  func testFamilyAliasesAndSuffixesMatch() {
    let matches: [(String, String)] = [
      ("haiku", "claude-haiku-4-5-20251001"), ("sonnet", "claude-sonnet-5-5"), ("opus", "claude-opus-5-5"),
      ("fable", "claude-fable-5-1"), ("opus[1m]", "claude-opus-5-5[1m]"), ("sonnet[1m]", "claude-sonnet-5-5[1m]"),
      ("claude-sonnet-5-5", "claude-sonnet-5-5"), ("claude-haiku-4-5", "claude-haiku-4-5"),
      ("claude-opus-5-5[1m]", "claude-opus-5-5[1m]"),
    ]
    for (requested, reported) in matches {
      XCTAssertTrue(ClaudeInitAttestation.modelMatches(requested: requested, reported: reported), "\(requested) \(reported)")
    }
  }

  /// ⟲ Another family, a suffix asked for but missing or added unasked, a look-alike family, or a
  /// full id that is not exactly the one asked for never match.
  func testOtherFamiliesSuffixesAndIDsNeverMatch() {
    let mismatches: [(String, String)] = [
      ("opus", "claude-sonnet-5-5"), ("haiku", "claude-sonnet-5-5"), ("opus", "claude-opus-5-5[1m]"),
      ("opus[1m]", "claude-opus-5-5"), ("opus[1m]", "claude-opus-5-5[2m]"), ("haiku", "claude-haikuX-4-5"),
      ("haiku", "claude-haiku-"), ("sonnet", "sonnet-evil"), ("fable", "fable-5-1"),
      ("claude-sonnet-5-5", "claude-opus-5-5"), ("claude-haiku-4-5", "claude-haiku-4-5-20251001"),
      ("claude-sonnet-5", "claude-sonnet-5-5"),
    ]
    for (requested, reported) in mismatches {
      XCTAssertFalse(ClaudeInitAttestation.modelMatches(requested: requested, reported: reported), "\(requested) \(reported)")
    }
  }

  /// ⟲ Round 2 (live): Claude lowercases what it reports — `opus[1M]` → claude-opus-5-5[1m`,
  /// `Sonnet` → claude-sonnet-5-5 — so names and suffixes compare without case.
  func testModelNamesAndSuffixesCompareWithoutCase() {
    let matches: [(String, String)] = [
      ("opus[1M]", "claude-opus-5-5[1m]"), ("Sonnet", "claude-sonnet-5-5"), ("HAIKU", "claude-haiku-4-5-20251001"),
      ("Claude-Sonnet-5-5", "claude-sonnet-5-5"), ("sonnet", "Claude-Sonnet-5-5"),
    ]
    for (requested, reported) in matches {
      XCTAssertTrue(ClaudeInitAttestation.modelMatches(requested: requested, reported: reported), "\(requested) \(reported)")
    }
    XCTAssertFalse(ClaudeInitAttestation.modelMatches(requested: "OPUS", reported: "claude-sonnet-5-5"))
  }

  /// ⟲ Round 2: a family alias matches only when the version starts right after it — a future family
  /// that starts with an existing one (`opus-mini`, `opusx`) never matches `opus`.
  func testAFamilyAliasNeedsItsVersionRightAfterIt() {
    for reported in ["claude-opus-5-5", "claude-opus-5-5[1m]"] {
      XCTAssertTrue(
        ClaudeInitAttestation.modelMatches(requested: reported.hasSuffix("]") ? "opus[1m]" : "opus", reported: reported),
        reported)
    }
    for reported in ["claude-opus-mini-1", "claude-opusx-5", "claude-opus-x5", "claude-opus--5"] {
      XCTAssertFalse(ClaudeInitAttestation.modelMatches(requested: "opus", reported: reported), reported)
    }
  }
}
