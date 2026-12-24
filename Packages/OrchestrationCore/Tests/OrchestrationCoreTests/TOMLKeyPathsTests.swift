import Foundation
import XCTest

@testable import OrchestrationCore

/// review-f2 B11: the Codex check reads a config's key paths as Codex does (TOML 1.1, codex-cli 0.157.1),
/// so no spelling of `mcp_servers.commandos` slips past it, and no value, comment or string counts as one.
final class TOMLKeyPathsTests: XCTestCase {
  private func names(_ text: String) throws -> Bool {
    try TOMLKeyPaths.paths(in: text).contains { key in
      zip(key, key.dropFirst()).contains { $0 == "mcp_servers" && $1 == "commandos" }
    }
  }

  /// ⟲ Every spelling Codex reads as the `commandos` table is found: headers (spaced, quoted, escaped —
  /// `\u`, `\U`, TOML 1.1's `\x`), sub-tables, arrays of tables, dotted keys, inline tables over lines.
  func testEverySpellingOfTheTableIsFound() throws {
    let spellings = [
      "[mcp_servers.commandos]\ncommand = \"x\"",
      "[mcp_servers.\"commandos\"]",
      "[mcp_servers.'commandos']",
      "[\"mcp_servers\".commandos]",
      "[ mcp_servers . commandos ]\ncommand = \"x\"",
      "[mcp_servers.\"\\u0063ommandos\"]",
      "[mcp_servers.\"\\U00000063ommandos\"]",
      "[mcp_servers.\"\\x63ommandos\"]",
      "[mcp_servers.commandos.env]\nA = \"1\"",
      "[[mcp_servers.commandos]]",
      "mcp_servers.commandos.command = \"x\"",
      "mcp_servers . \"commandos\" . command = \"x\"",
      "mcp_servers = { commandos = { command = \"x\" } }",
      "mcp_servers = { commandos = {\n  command = \"x\", # ours\n} }",
      "[mcp_servers]\ncommandos = { command = \"x\", }",
      "[mcp_servers]\n\"commandos\".command = \"x\"",
      "[mcp_servers]\ncommandos.args = [\"a\", \"]\"]",
      "[profiles.p.mcp_servers.commandos]",
      "mcp_servers = [{ commandos = 1 }]",
      "\u{FEFF}[mcp_servers.commandos]",
      "model = \"o3\"\r\n[mcp_servers.commandos]\r\ncommand = \"x\"\r\n",
      "# it's \"quoted\" [and] {odd}\n[mcp_servers.commandos]",
      "note = \"\"\"\n[x]\n\"\"\"\n[mcp_servers.commandos]",
      "note = \"\"\"a\"\"\"\"\n[mcp_servers.commandos]",
      "note = '''a'''''\n[mcp_servers.commandos]",
      "when = 1979-05-27 07:32:00Z\n[mcp_servers.commandos]",
    ]
    for text in spellings {
      XCTAssertTrue(try names(text), "missed: \(text.debugDescription)")
    }
  }

  /// ⟲ A comment, a value or a string that only mentions it is not the table, nor is another name.
  func testOnlyTheTableItselfCounts() throws {
    let others = [
      "# [mcp_servers.commandos]",
      "[mcp_servers.github]\ncommand = \"commandos\"\nargs = [\"mcp_servers.commandos\"]",
      "note = \"[mcp_servers.commandos]\"",
      "note = \"a \\\"quoted\\\" [mcp_servers.commandos]\"",
      "note = 'C:\\[mcp_servers.commandos]'",
      "note = \"\"\"\n[mcp_servers.commandos]\n\"\"\"",
      "note = \"\"\" a \\\"\"\" still inside [mcp_servers.commandos] \"\"\"",
      "note = '''\n[mcp_servers.commandos]\n'''",
      "[projects.\"/private/tmp/commandos\"]\ntrust_level = \"trusted\"",
      "[mcp_servers.commandos_extra]",
      "[mcp_servers.CommandOS]",
      "[other.commandos]",
      "[mcp_servers]\nother = { env = { commandos = \"1\" } }",
      "mcp_servers = {}",
      "",
    ]
    for text in others {
      XCTAssertFalse(try names(text), "counted: \(text.debugDescription)")
    }
  }

  /// A real config's paths, in order: values skipped, every key kept.
  func testARealConfigReadsAsItsKeys() throws {
    let text = """
      model = "gpt-6-sol"   # the default
      approval_policy = "on-request"
      sandbox_permissions = ["disk-full-read-access", "a [b] {c} 'd'"]
      tries = [1, 2.5, -3, +inf, nan, 0x1F, 1e6, true, 2026-10-08]

      [mcp_servers.github]
      command = "npx"
      args = [
        "-y",   # a comment inside
        "@modelcontextprotocol/server-github",
      ]
      env = { GITHUB_HOST = "github.com", nested = { a = 1 } }

      [[profiles.fast.rules]]
      pattern = '''
      [mcp_servers.commandos]
      '''
      """
    XCTAssertEqual(
      try TOMLKeyPaths.paths(in: text),
      [
        ["model"], ["approval_policy"], ["sandbox_permissions"], ["tries"],
        ["mcp_servers", "github"], ["mcp_servers", "github", "command"], ["mcp_servers", "github", "args"],
        ["mcp_servers", "github", "env"], ["mcp_servers", "github", "env", "GITHUB_HOST"],
        ["mcp_servers", "github", "env", "nested"], ["mcp_servers", "github", "env", "nested", "a"],
        ["profiles", "fast", "rules"], ["profiles", "fast", "rules", "pattern"],
      ])
  }

  /// ⟲ What the reader doesn't understand throws: the check then fails closed.
  func testWhatItCannotReadThrows() {
    let broken = [
      "[mcp_servers.commandos",
      "a = \"unterminated",
      "a = \"\"\"never closed",
      "ümlaut = 1",
      "a = 1 \"x\"",
      "[mcp_servers.\"\\q\"]",
      "[mcp_servers.\"\\u00\"]",
      "a = 1\rb = 2",
      "a =",
      "= 1",
      "a = [1, 2",
      "a = { b = 1",
      "[\"\"\"x\"\"\"]",
    ]
    for text in broken {
      XCTAssertThrowsError(try TOMLKeyPaths.paths(in: text), "read: \(text.debugDescription)")
    }
  }

  private func nested(_ open: String, _ close: String, depth: Int, inner: String = "") -> String {
    "a = " + String(repeating: open, count: depth) + inner + String(repeating: close, count: depth)
  }

  /// ⟲ (review-cx) Nesting deeper than codex-cli 0.157.1 reads — 80 arrays or inline tables; it refuses
  /// 81 (lane probe) — throws, so the check fails closed and the reader's recursion stays shallow. 80
  /// levels still read.
  func testNestingDeeperThanCodexReadsThrows() {
    XCTAssertNoThrow(try TOMLKeyPaths.paths(in: nested("[", "]", depth: 80)))
    XCTAssertNoThrow(try TOMLKeyPaths.paths(in: nested("{b=", "}", depth: 80, inner: "1")))
    XCTAssertThrowsError(try TOMLKeyPaths.paths(in: nested("[", "]", depth: 81)))
    XCTAssertThrowsError(try TOMLKeyPaths.paths(in: nested("{b=", "}", depth: 81, inner: "1")))
    XCTAssertThrowsError(try TOMLKeyPaths.paths(in: nested("[{b=", "}]", depth: 41, inner: "1")))
  }

  /// ⟲ (review-cx) A 1000-level config read on a thread of its own — as the launch lookups read it, on a
  /// 512 KB stack — throws. It never runs off the stack (SIGBUS killed CommandOS before).
  func testADeepConfigOnADetachedThreadThrowsWithoutACrash() {
    let done = DispatchSemaphore(value: 0)
    let outcome = UserConfig("not read")
    let texts = [nested("[", "]", depth: 1000), nested("{b=", "}", depth: 1000, inner: "1")]
    Thread.detachNewThread {
      let threw = texts.allSatisfy { (try? TOMLKeyPaths.paths(in: $0)) == nil }
      outcome.value = threw ? "threw" : "read"
      done.signal()
    }
    XCTAssertEqual(done.wait(timeout: .now() + 10), .success)
    XCTAssertEqual(outcome.value, "threw")
  }
}
