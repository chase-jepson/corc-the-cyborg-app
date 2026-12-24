import AgentStateCore
import Darwin
import Foundation
import XCTest

@testable import AgentBridgeCore

/// The `commandos-agent` command line (plan §3.3, §3.6, I27, I29, S5 #5, S5 #7).
final class HelperInvocationTests: XCTestCase {
  private var scratch: Scratch!

  override func setUpWithError() throws {
    scratch = try Scratch()
  }

  override func tearDown() {
    XCTAssertEqual(ChildProcesses.killAll(), 0, "a child was left running")
    scratch?.remove()
    super.tearDown()
  }

  /// A value with everything a shell would change: spaces, both quote kinds, `$`, `;`, a backquote, a
  /// backslash and a glob.
  static let oddText = #"odd dir 'q' "d" $HOME;x `y` \z *"#

  private let hook = HelperInvocation(
    subcommand: .hook, dataRoot: "/private/tmp/s5 data", socketPath: "/private/tmp/s5 data/run/agent.sock",
    agent: TestAgents.a, event: "PermissionRequest")

  func testEachSubcommandRoundTrips() throws {
    let statusLine = HelperInvocation(
      subcommand: .statusline, dataRoot: "/private/tmp/d", socketPath: "/private/tmp/d/s", agent: TestAgents.aNext,
      command: #"node "/private/tmp/x/statusline.js""#)
    let mcp = HelperInvocation(subcommand: .mcp, dataRoot: "/private/tmp/d", socketPath: "/private/tmp/d/s", agent: TestAgents.b)
    for invocation in [hook, statusLine, mcp] {
      XCTAssertEqual(try HelperInvocation.parse(invocation.arguments), invocation)
    }
    XCTAssertEqual(
      hook.arguments,
      ["hook", "--data-root", "/private/tmp/s5 data", "--socket", "/private/tmp/s5 data/run/agent.sock", "--agent",
       "00000000-0000-4000-8000-0000000000a1", "--generation", "1", "--event", "PermissionRequest"])
  }

  /// ⟲ I27: the data root and the socket are required on every subcommand — the helper has no other
  /// way to find them, so nothing can come from HOME.
  func testDataRootAndSocketAreRequired() {
    for subcommand in HelperSubcommand.allCases {
      let full = HelperInvocation(
        subcommand: subcommand, dataRoot: "/private/tmp/d", socketPath: "/private/tmp/d/s", agent: TestAgents.a,
        event: subcommand == .hook ? "Stop" : nil)
      for option in [HelperInvocation.dataRootOption, HelperInvocation.socketOption] {
        var words = full.arguments
        let index = words.firstIndex(of: option)!
        words.removeSubrange(index...index + 1)
        XCTAssertThrowsError(try HelperInvocation.parse(words), "\(subcommand) without \(option)") {
          XCTAssertEqual($0 as? HelperArgumentError, .missingOption(option))
        }
      }
    }
  }

  func testBadArgumentsAreRefused() {
    let cases: [([String], HelperArgumentError)] = [
      ([], .missingSubcommand),
      (["status"], .unknownSubcommand("status")),
      (hook.arguments + ["--event", "Stop"], .repeatedOption("--event")),
      (hook.arguments + ["--verbose", "1"], .unknownOption("--verbose")),
      (hook.arguments + ["--data-root"], .repeatedOption("--data-root")),
      (Array(hook.arguments.dropLast()), .missingValue("--event")),
      (replacing("--data-root", with: "relative/path"), .badDataRoot("relative/path")),
      (replacing("--data-root", with: "/private/tmp/../etc"), .badDataRoot("/private/tmp/../etc")),
      (replacing("--socket", with: "/" + String(repeating: "s", count: 103)), .badSocket("/" + String(repeating: "s", count: 103))),
      // A value that looks like an option is never taken as a path (the data root and socket are full
      // paths, so they start with "/").
      (replacing("--data-root", with: "-x"), .badDataRoot("-x")),
      (replacing("--socket", with: "--agent"), .badSocket("--agent")),
      (replacing("--agent", with: "not-an-id"), .badAgent("not-an-id")),
      (replacing("--generation", with: "0"), .badGeneration("0")),
      (replacing("--generation", with: "-1"), .badGeneration("-1")),
      (replacing("--event", with: "Stop;rm"), .badEvent("Stop;rm")),
      (["mcp"] + Array(hook.arguments.dropFirst()), .unknownOption("--event")),
    ]
    for (words, expected) in cases {
      XCTAssertThrowsError(try HelperInvocation.parse(words), "\(words)") {
        XCTAssertEqual($0 as? HelperArgumentError, expected, "\(words)")
      }
    }
  }

  /// I29: the user's command is exactly one word after `--`.
  func testTheStatusLineCommandIsOneArgumentAfterTheSeparator() throws {
    let base = ["statusline", "--data-root", "/private/tmp/d", "--socket", "/private/tmp/d/s", "--agent",
                TestAgents.a.agentID.description, "--generation", "1"]
    XCTAssertEqual(try HelperInvocation.parse(base + ["--", Self.oddText]).command, Self.oddText)
    XCTAssertNil(try HelperInvocation.parse(base).command)
    XCTAssertNil(try HelperInvocation.parse(base + ["--"]).command)
    XCTAssertThrowsError(try HelperInvocation.parse(base + ["--", "node", "x.js"])) {
      XCTAssertEqual($0 as? HelperArgumentError, .commandNotOneArgument(2))
    }
    // The command is found even when the options before it are bad: the exec never depends on them.
    XCTAssertEqual(try HelperInvocation.statusLineCommand(in: ["statusline", "--bad", "--", "echo hi"]), "echo hi")
  }

  /// ⟲ I29: a hook command string, run through `/bin/sh -c` exactly as Claude runs it, hands the
  /// helper every argument intact — the helper path, data root and socket holding spaces, both quote
  /// kinds, `$`, `;` and more. A stand-in "helper" at the odd path prints its argv, one per NUL.
  func testShellQuotedHookCommandReachesTheHelperIntact() throws {
    let folder = try scratch.folder(Self.oddText)
    let printer = folder.appendingPathComponent("commandos-agent \"x\" 'y'")
    try Data("#!/bin/sh\nfor a in \"$@\"; do printf '%s\\0' \"$a\"; done\n".utf8).write(to: printer)
    chmod(printer.path, 0o755)
    let invocation = HelperInvocation(
      subcommand: .hook, dataRoot: folder.path + "/data " + Self.oddText,
      socketPath: "/private/tmp/" + #"s 'q' "d" $x;y"#, agent: TestAgents.a, event: "Stop")
    let command = invocation.shellCommand(helperPath: printer.path)

    let finished = try XCTUnwrap(try Child.run(URL(fileURLWithPath: "/bin/sh"), ["-c", command]))
    XCTAssertTrue(finished.exitedZero, text(finished.stderr))
    let received = finished.stdout.split(separator: 0, omittingEmptySubsequences: false).dropLast().map { text(Data($0)) }
    XCTAssertEqual(received, invocation.arguments)
  }

  /// ⟲ I29 at the byte level: a `'` followed by a combining mark (U+0301, U+20DD, U+FE0F) is one Swift
  /// `Character`, but `sh` reads bytes — the quote must still be escaped. Built at run time; compared as
  /// UTF-8 bytes (String `==` is canonical equivalence). The injected `touch` never runs.
  func testAQuoteFollowedByACombiningMarkIsStillEscaped() throws {
    let printer = scratch.file("print-args")
    try Data("#!/bin/sh\nfor a in \"$@\"; do printf '%s\\0' \"$a\"; done\n".utf8).write(to: printer)
    chmod(printer.path, 0o755)
    let marks: [UInt32] = [0x301, 0x20DD, 0xFE0F]
    let values = marks.map { "a'" + String(Unicode.Scalar($0)!) + "; touch INJECTED #" }
    let command = ShellQuoting.command([printer.path] + values)

    let finished = try XCTUnwrap(try Child.run(URL(fileURLWithPath: "/bin/sh"), ["-c", command], directory: scratch.url))
    XCTAssertTrue(finished.exitedZero, text(finished.stderr))
    let received = finished.stdout.split(separator: 0, omittingEmptySubsequences: false).dropLast().map { Array($0) }
    XCTAssertEqual(received, values.map { Array($0.utf8) })
    XCTAssertFalse(FileManager.default.fileExists(atPath: scratch.file("INJECTED").path), "the shell ran injected text")
  }

  func testQuotingKeepsEveryCharacter() {
    XCTAssertEqual(ShellQuoting.quoted("it's"), #"'it'\''s'"#)
    XCTAssertEqual(ShellQuoting.quoted(""), "''")
    XCTAssertEqual(ShellQuoting.command(["a b", "$c"]), "'a b' '$c'")
  }

  private func replacing(_ option: String, with value: String) -> [String] {
    var words = hook.arguments
    words[words.firstIndex(of: option)! + 1] = value
    return words
  }
}
