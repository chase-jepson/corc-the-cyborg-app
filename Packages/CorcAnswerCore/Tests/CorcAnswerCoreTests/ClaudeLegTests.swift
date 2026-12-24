import CommandOSShell
import Foundation
import SessionAllocation
import XCTest

@testable import CorcAnswerCore
@_spi(CorcAnswer) @testable import PlaybookRunner

/// Item 2 (plan §4.5, MUST-2): the Claude leg's argv is P0's, its init is checked before any reply line
/// is read and a mismatch kills the run, its environment is the audit's strip; P0's reader rules.
final class ClaudeLegTests: XCTestCase {
  private var scratch: CorcScratch!

  override func setUpWithError() throws {
    scratch = try CorcScratch()
  }

  override func tearDownWithError() throws {
    scratch.finish()
  }

  private func ask(_ claude: URL, _ question: String = "What does rotate now do?") async -> CorcAnswer {
    let engine = CorcAnswerEngine.test(help: CorcTestHelp.help, fence: .refusingForTests)
    return await engine.answer(
      CorcQuestion(question)!, accounts: [scratch.claudeAccount(claude)], counts: CorcFixtures.counts,
      places: scratch.places, control: BoundedProcessControl())
  }

  /// ⟲ The argv is P0 row C9's exactly — every flag in its order, `--tools ""` among them — with Corc's
  /// own rules as the system prompt; the message comes on stdin and the work folder is the folder.
  func testTheArgvIsP0sZeroToolForm() async throws {
    var expected = try CorcFixtures.p0ClaudeArgv()
    let promptIndex = try XCTUnwrap(expected.firstIndex(of: "--system-prompt")) + 1
    expected[promptIndex] = CorcPrompt.rules
    XCTAssertEqual(CorcClaudeLeg.arguments, expected)
    XCTAssertEqual(expected[try XCTUnwrap(expected.firstIndex(of: "--tools")) + 1], "")

    let claude = try scratch.fakeClaude(try CorcFixtures.claudeAnswer("Rotation moves a full session.\nHelp: context-and-rotation"))
    let answer = await ask(claude)

    XCTAssertEqual(scratch.calls, [expected])
    XCTAssertEqual(scratch.text("cwd.txt").trimmingCharacters(in: .newlines), scratch.work)
    XCTAssertTrue(scratch.text("stdin.txt").hasSuffix("Question:\nWhat does rotate now do?"))
    XCTAssertEqual(
      answer, .answered(CorcReply(text: "Rotation moves a full session.", topicIDs: ["context-and-rotation"]), by: .claude))
  }

  /// ⟲ The environment: the audit's strip (no billing variable, no inherited account home, no host
  /// marker, no git), the default account with no `CLAUDE_CONFIG_DIR`, Claude's memory off.
  func testTheEnvironmentIsTheAuditStrip() async throws {
    let claude = try scratch.fakeClaude(try CorcFixtures.claudeAnswer("ok\nHelp: sessions"))
    _ = await ask(claude)

    let environment = Set(scratch.text("env.txt").split(separator: "\n").map(String.init))
    let names = Set(environment.map { String($0.prefix { $0 != "=" }) })
    for name in ["ANTHROPIC_API_KEY", "OPENAI_API_KEY", "CLAUDE_CONFIG_DIR", "CLAUDECODE", "GIT_DIR"] {
      XCTAssertFalse(names.contains(name), name)
    }
    XCTAssertTrue(environment.contains("CLAUDE_CODE_DISABLE_AUTO_MEMORY=1"))
    XCTAssertTrue(environment.contains("COMMANDOS_AGENT_SESSION=1"))
    XCTAssertTrue(environment.contains("HOME=\(scratch.url("home").path)"))
    XCTAssertTrue(environment.contains("GIT_CEILING_DIRECTORIES=\(scratch.url("data/corc").path)"), "review MUST-1")
  }

  /// ⟲ Review L5: stdin starts with the fixed index heading, never with the question, so a typed
  /// "/model opus" can never be read as a slash command.
  func testStdinStartsWithTheFixedHeadingNotTheQuestion() async throws {
    let claude = try scratch.fakeClaude(try CorcFixtures.claudeAnswer("ok\nHelp: sessions"))
    _ = await ask(claude, "/model opus")

    let sent = scratch.text("stdin.txt")
    XCTAssertTrue(sent.hasPrefix("Topic index (id: title — first line):\n"), String(sent.prefix(80)))
    XCTAssertTrue(sent.hasSuffix("Question:\n/model opus"))
  }

  /// ⟲ An init that breaks the expectation kills the run on its own line: the reply after it is
  /// never read, and the run ends long before the fake's 30 s sleep. P0 C2's control init (tools
  /// loaded) is the case.
  func testAnInitMismatchKillsBeforeAnyReplyLine() async throws {
    var lines = try CorcFixtures.claudeAnswer("LEAKED REPLY\nHelp: sessions")
    lines[0] = lines[0].replacingOccurrences(of: #""tools": []"#, with: #""tools": ["Read", "Task"]"#)
    let claude = try scratch.fakeClaude(Array(lines.prefix(1)), after: "sleep 30; cat '\(scratch.root.path)/claude.jsonl'")
    let start = Date()
    let answer = await ask(claude)

    XCTAssertEqual(answer, .failed(topicIDs: CorcTestHelp.help.lookupTopics("What does rotate now do?")))
    XCTAssertLessThan(Date().timeIntervalSince(start), 5)
  }

  /// Other init mismatches fail the same way: an API key in play, another folder, a non-Haiku model.
  func testEveryInitFieldIsChecked() async throws {
    let broken = [
      (#""apiKeySource": "none""#, #""apiKeySource": "ANTHROPIC_API_KEY""#),
      (#""cwd": "__CWD__""#, #""cwd": "/private/tmp/elsewhere""#),
      (#""model": "claude-haiku-5-5""#, #""model": "claude-opus-5-5""#),
      (#""permissionMode": "dontAsk""#, #""permissionMode": "bypassPermissions""#),
      (#""mcp_servers": []"#, #""mcp_servers": [{"name": "x", "status": "connected"}]"#),
    ]
    for (good, bad) in broken {
      var lines = try CorcFixtures.claudeAnswer("ok\nHelp: sessions")
      XCTAssertTrue(lines[0].contains(good), good)
      lines[0] = lines[0].replacingOccurrences(of: good, with: bad)
      let answer = await ask(try scratch.fakeClaude(lines))
      guard case .failed = answer else { return XCTFail("\(bad): \(answer)") }
    }
  }

  /// A tool call in the stream is a kill even after a good init (the CLI refuses it too, P0 C3).
  func testAToolCallKills() async throws {
    let lines = try CorcFixtures.p0Lines("claude/c-mock-bash-1.stdout.jsonl").map {
      $0.replacingOccurrences(of: #""apiKeySource": "ANTHROPIC_API_KEY""#, with: #""apiKeySource": "none""#)
    }
    guard case .failed = await ask(try scratch.fakeClaude(lines)) else { return XCTFail("a tool call passed") }
  }

  /// ⟲ P0 C10: signed out ends `subtype: success` with `is_error: true`: the signed-out words, never
  /// the CLI's text as an answer.
  func testSignedOutGivesTheSignedOutWords() async throws {
    let answer = await ask(try scratch.fakeClaude(try CorcFixtures.p0Lines("claude/c-signedout-1.stdout.jsonl"), after: "exit 1"))
    XCTAssertEqual(answer, .signedOut(.claude, topicIDs: CorcTestHelp.help.lookupTopics("What does rotate now do?")))
    XCTAssertEqual(answer.words, ["Claude is signed out.", "Sign in to Claude or Codex for typed answers."])
  }

  /// P0's reader rules: `rate_limit_event`, thinking and `system` lines are skipped, the result is read.
  func testUnknownLinesAreSkipped() async throws {
    let lines = try CorcFixtures.claudeAnswer("Use Rotate Now.\nHelp: context-and-rotation")
    XCTAssertTrue(lines.contains { $0.contains("rate_limit_event") })
    XCTAssertTrue(lines.contains { $0.contains("thinking_tokens") })
    guard case .answered(let reply, .claude) = await ask(try scratch.fakeClaude(lines)) else { return XCTFail() }
    XCTAssertEqual(reply.text, "Use Rotate Now.")
  }

  /// An error result that is not signed out (P0 C3's `error_max_turns`) is a failed call.
  func testAnErrorResultFails() async throws {
    var lines = try CorcFixtures.claudeAnswer("half")
    lines[lines.count - 1] = lines[lines.count - 1].replacingOccurrences(of: #""is_error":false"#, with: #""is_error":true"#)
    XCTAssertTrue(lines.last!.contains(#""is_error":true"#))
    guard case .failed = await ask(try scratch.fakeClaude(lines)) else { return XCTFail() }
  }
}
