import CommandOSShell
import Foundation
import SessionAllocation
import XCTest

@testable import CorcAnswerCore
@_spi(CorcAnswer) @testable import PlaybookRunner

/// Item 5 (plan §4.5, §4.5b): the Codex leg reads the exact version first; only a version with a Corc
/// list gets a `codex exec`, through the seam (here past the gate, `@testable`), with Corc's own list.
/// An audit pin alone never enables it. A banned, collaboration or shell item kills.
final class CodexLegTests: XCTestCase {
  private var scratch: CorcScratch!

  override func setUpWithError() throws {
    scratch = try CorcScratch()
  }

  override func tearDownWithError() throws {
    scratch.finish()
  }

  private let question = "how do i commit my changes"

  private func ask(
    _ codex: URL, fence: CorcCodexFenceAccess = .openForTests, lists: [CorcCodexToolList] = CorcCodexToolList.pinned
  ) async -> CorcAnswer {
    let engine = CorcAnswerEngine.test(help: CorcTestHelp.help, fence: fence, lists: lists)
    return await engine.answer(
      CorcQuestion(question)!, accounts: [scratch.codexAccount(codex)], counts: CorcFixtures.counts,
      places: scratch.places, control: BoundedProcessControl())
  }

  private var lookup: [String] { CorcTestHelp.help.lookupTopics(question) }

  /// The exec calls a fake got (not `--version`, not `login status`).
  private var execCalls: [[String]] { scratch.calls.filter { $0.first == "exec" } }

  /// A clean call: version, sign-in check, then one `exec` with Corc's argv and its own list from this
  /// package's resources; the reply comes from the report file; CODEX_HOME is the account's.
  func testACleanCallUsesCorcsListAndItsHome() async throws {
    let codex = try scratch.fakeCodex(
      lines: CorcFixtures.codexOpening + [try CorcFixtures.codexMessage("stream"), CorcFixtures.codexCompleted],
      report: "Open Git in the sidebar and click Commit.\nHelp: git")
    let answer = await ask(codex)

    XCTAssertEqual(answer, .answered(CorcReply(text: "Open Git in the sidebar and click Commit.", topicIDs: ["git"]), by: .codex))
    XCTAssertEqual(scratch.calls.map { Array($0.prefix(2)) }, [["--version"], ["login", "status"], ["exec", "--ignore-user-config"]])
    let arguments = try XCTUnwrap(execCalls.first)
    let catalog = arguments[try XCTUnwrap(arguments.firstIndex(of: #"model_reasoning_effort="low""#)) - 2]
    XCTAssertTrue(catalog.hasPrefix("model_catalog_json="), catalog)
    XCTAssertTrue(catalog.contains("/\(CorcCodexToolList.resourceBundleName)/"), catalog)
    XCTAssertTrue(catalog.hasSuffix(#"/CorcCodexToolLists/codex-cli-0.164.0.json""#), catalog)
    XCTAssertFalse(catalog.contains(CodexToolList.resourceBundleName), "Corc read the audit's list")
    XCTAssertTrue(arguments.contains("analytics.enabled=false"))
    XCTAssertTrue(scratch.text("env.txt").split(separator: "\n").contains("CODEX_HOME=\(scratch.url("codex-home").path)"[...]))
    XCTAssertTrue(scratch.text("stdin.txt").hasPrefix(CorcPrompt.rules), "Codex gets the rules at the top of stdin")
  }

  /// ⟲ A version with no Corc list: no `exec`, and the local lookup says so in plain words.
  func testAVersionWithNoCorcListStartsNoCall() async throws {
    let codex = try scratch.fakeCodex(version: "codex-cli 0.165.0", lines: [], report: "LEAK")
    let answer = await ask(codex, fence: .refusingForTests)

    XCTAssertEqual(answer, .helpPages(.codexNotChecked, topicIDs: lookup))
    XCTAssertEqual(answer.words, ["I can't use this Codex version yet. These Help pages match:"])
    XCTAssertEqual(scratch.calls, [["--version"]])
  }

  /// ⟲ An audit pin alone never enables Corc's leg: 0.157.1 has an audit list and no Corc list.
  func testAnAuditPinAloneNeverEnablesTheLeg() async throws {
    XCTAssertTrue(CodexToolList.pinned.contains { $0.version.description == "0.157.1" })
    let codex = try scratch.fakeCodex(version: "codex-cli 0.157.1", lines: [], report: "LEAK")
    let answer = await ask(codex, fence: .refusingForTests)

    XCTAssertEqual(answer, .helpPages(.codexNotChecked, topicIDs: lookup))
    XCTAssertEqual(scratch.calls, [["--version"]])
    XCTAssertNil(CorcCodexToolList.list(forVersionLine: "codex-cli 0.157.1"))
  }

  /// A version line that is not exactly `codex-cli x.y.z` has no list either.
  func testAnOddVersionLineHasNoList() {
    for line in ["0.164.0", "codex-cli 0.164", "codex-cli 0.164.0 extra", "codex 0.164.0", ""] {
      XCTAssertNil(CorcCodexToolList.list(forVersionLine: line), line)
    }
    XCTAssertEqual(CorcCodexToolList.list(forVersionLine: "codex-cli 0.164.0")?.fileName, "codex-cli-0.164.0.json")
  }

  /// P0 X18: a signed-out `login status` gives the signed-out words, and no `exec` runs.
  func testSignedOutStartsNoCall() async throws {
    let codex = try scratch.fakeCodex(loginExit: 1, lines: [], report: "LEAK")
    let answer = await ask(codex, fence: .refusingForTests)

    XCTAssertEqual(answer, .signedOut(.codex, topicIDs: lookup))
    XCTAssertEqual(answer.words, ["Codex is signed out.", "Sign in to Claude or Codex for typed answers."])
    XCTAssertTrue(execCalls.isEmpty)
  }

  /// ⟲ A shell item (P0 X15's first command), a banned item or a collaboration tool kills: the failure
  /// words, never the report the fake would write after it.
  func testKilledCallsFail() async throws {
    let items = [
      #"{"type":"item.started","item":{"id":"item_0","type":"command_execution","command":"/bin/zsh -lc 'rg --files'","aggregated_output":"","exit_code":null,"status":"in_progress"}}"#,
      #"{"type":"item.started","item":{"id":"item_0","type":"mcp_tool_call"}}"#,
      #"{"type":"item.started","item":{"id":"item_0","type":"collab_tool_call","tool":"spawn_agent"}}"#,
    ]
    for item in items {
      let codex = try scratch.fakeCodex(lines: CorcFixtures.codexOpening + [item], after: "sleep 30", report: "LEAK")
      let start = Date()
      let answer = await ask(codex)
      XCTAssertEqual(answer, .failed(topicIDs: lookup), item)
      XCTAssertEqual(answer.words, ["That did not work. Try again in a moment."])
      XCTAssertLessThan(Date().timeIntervalSince(start), 6, item)
    }
  }

  /// A report a previous call left is removed first: a call that writes none never shows it.
  func testAStaleReportIsNeverShown() async throws {
    let reply = scratch.url("data/corc/reply")
    try FileManager.default.createDirectory(at: reply, withIntermediateDirectories: true)
    try Data("STALE ANSWER\nHelp: git".utf8).write(to: reply.appendingPathComponent("agent-report.txt"))
    let codex = try scratch.fakeCodex(
      lines: CorcFixtures.codexOpening + [try CorcFixtures.codexMessage("Fresh answer.\nHelp: git"), CorcFixtures.codexCompleted])
    let answer = await ask(codex)

    XCTAssertEqual(answer, .answered(CorcReply(text: "Fresh answer.", topicIDs: ["git"]), by: .codex))
  }

  /// The live seam behind the closed gate: the leg is never picked, so no process starts at all.
  func testTheClosedGateStartsNothing() async throws {
    XCTAssertFalse(CorcCodexFenceAccess.live.isOpen())
    let codex = try scratch.fakeCodex(lines: [], report: "LEAK")
    let answer = await ask(codex, fence: .live)

    XCTAssertEqual(answer, .helpPages(.codexOff, topicIDs: lookup))
    XCTAssertEqual(answer.words, ["I can't use Codex for answers yet. These Help pages match:"])
    XCTAssertTrue(scratch.calls.isEmpty)
  }
}
