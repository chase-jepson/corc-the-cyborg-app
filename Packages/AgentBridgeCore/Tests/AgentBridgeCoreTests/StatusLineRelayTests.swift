import AgentStateCore
import Darwin
import Foundation
import XCTest

@testable import AgentBridgeCore

/// `commandos-agent statusline` as a process (plan §3.3 #2, A5 final form, S5 #7, I15, I29, PF5): it
/// spools a projection, then becomes the user's own status-line command with the same stdin. His
/// output and exit code are his own, byte for byte; the helper never prints; a spool failure never
/// skips his command. Run through `bridge-probe agent`, the helper with a stand-in line builder.
final class StatusLineRelayTests: XCTestCase {
  static let processLimit: TimeInterval = 5
  static let shell = URL(fileURLWithPath: "/bin/sh")

  private var scratch: Scratch!
  private var layout: AgentDataLayout!
  private var statusStdin: Data!

  override func setUpWithError() throws {
    scratch = try Scratch()
    layout = try makeDataRoot(in: scratch)
    let fixtureLines = try fixture("claude/statusline-stdin.jsonl").split(separator: 0x0A)
    statusStdin = Data(fixtureLines[1]) + Data("\n".utf8)
  }

  override func tearDown() {
    XCTAssertEqual(ChildProcesses.killAll(), 0, "a status line was left running")
    scratch?.remove()
    super.tearDown()
  }

  private var spool: URL { layout.signalsFile(TestAgents.a.agentID) }

  private func invocation(_ command: String?, dataRoot: String? = nil) -> HelperInvocation {
    HelperInvocation(
      subcommand: .statusline, dataRoot: dataRoot ?? layout.dataFolder.path,
      socketPath: layout.dataFolder.path + "/run/agent.sock", agent: TestAgents.a, command: command)
  }

  private func relay(_ arguments: [String], stdin: Data) throws -> Finished {
    try XCTUnwrap(try Child.run(probeURL, ["agent"] + arguments, stdin: stdin, directory: scratch.url, limit: Self.processLimit))
  }

  private func direct(_ command: String, stdin: Data) throws -> Finished {
    try XCTUnwrap(try Child.run(Self.shell, ["-c", command], stdin: stdin, directory: scratch.url, limit: Self.processLimit))
  }

  private func assertSame(_ relayed: Finished, _ direct: Finished, _ name: String, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(text(relayed.stdout), text(direct.stdout), "\(name): stdout", file: file, line: line)
    XCTAssertEqual(relayed.stdout, direct.stdout, "\(name): stdout bytes", file: file, line: line)
    XCTAssertEqual(relayed.stderr, direct.stderr, "\(name): stderr", file: file, line: line)
    XCTAssertEqual(relayed.status, direct.status, "\(name): status", file: file, line: line)
    XCTAssertEqual(relayed.reason, direct.reason, "\(name): how it ended", file: file, line: line)
  }

  /// ⟲ The chained status line prints exactly what the user's command prints run directly on the same
  /// stdin — stdout, stderr — and ends the same way: his exit code, or his signal, passes through.
  func testOutputAndExitAreTheUsersOwn() throws {
    let commands = [
      ("echo the input", "cat"),
      ("both streams", #"printf 'Haiku · %s bytes\n' "$(wc -c | tr -d ' ')"; printf 'warn\n' >&2"#),
      ("exit code", "printf 'x'; exit 7"),
      ("signal", "kill -TERM $$"),
      ("no output", "cat >/dev/null"),
    ]
    for (name, command) in commands {
      assertSame(try relay(invocation(command).arguments, stdin: statusStdin), try direct(command, stdin: statusStdin), name)
    }
    XCTAssertEqual(lines(of: spool).count, commands.count, "one spool line per run")
  }

  /// Any size of stdin arrives whole: a pipe up to 64 KB (a temp file if the pipe would block), an
  /// unlinked temp file above — nothing left behind.
  func testALargeStdinReachesTheCommandWhole() throws {
    for kilobytes in [0, 16, 60, 64, 65, 300] {
      let input = Data(repeating: 0x7A, count: kilobytes * 1024)
      assertSame(try relay(invocation("cat").arguments, stdin: input), try direct("cat", stdin: input), "\(kilobytes) KB")
    }
    let left = try FileManager.default.contentsOfDirectory(atPath: layout.dataFolder.path)
    XCTAssertFalse(left.contains { $0.hasPrefix(StdinStaging.temporaryPrefix) }, "\(left)")
  }

  /// ⟲ A spool failure never skips the exec: a missing data root, a folder at the spool, bad options
  /// before `--`, or a spool that blocks (a pipe nobody reads) — his output comes all the same.
  func testASpoolFailureNeverSkipsTheCommand() throws {
    let command = "cat; echo done"
    let expected = try direct(command, stdin: statusStdin)
    var badOptions = invocation(command).arguments
    badOptions.removeSubrange(badOptions.firstIndex(of: "--agent")!...badOptions.firstIndex(of: "--agent")! + 1)
    try FileManager.default.createDirectory(at: layout.signalsFile(TestAgents.b.agentID), withIntermediateDirectories: true)
    var otherAgent = invocation(command).arguments
    otherAgent[otherAgent.firstIndex(of: "--agent")! + 1] = TestAgents.b.agentID.description
    let cases: [(String, [String])] = [
      ("missing data root", invocation(command, dataRoot: scratch.path + "/nowhere").arguments),
      ("folder at the spool", otherAgent),
      ("bad options", badOptions),
    ]
    for (name, arguments) in cases {
      assertSame(try relay(arguments, stdin: statusStdin), expected, name)
    }

    XCTAssertEqual(mkfifo(spool.path, 0o600), 0)
    let stalled = try relay(invocation(command).arguments, stdin: statusStdin)
    assertSame(stalled, expected, "stalled spool")
    XCTAssertLessThan(stalled.seconds, Self.processLimit)
  }

  /// No user status line: nothing printed, exit 0 — and the projection is still spooled (it is the
  /// Claude context source).
  func testNoCommandPrintsNothing() throws {
    var separatorOnly = invocation(nil).arguments
    separatorOnly.append("--")
    for arguments in [invocation(nil).arguments, separatorOnly, invocation("").arguments] {
      let finished = try relay(arguments, stdin: statusStdin)
      XCTAssertTrue(finished.exitedZero)
      XCTAssertEqual(finished.stdout, Data())
      XCTAssertEqual(finished.stderr, Data())
    }
    XCTAssertEqual(lines(of: spool).count, 3)
  }

  /// ⟲ The helper never chains to itself: a command that is a `commandos-agent statusline` is never
  /// run, and nothing is printed.
  func testTheHelperNeverRunsItselfAsTheCommand() throws {
    let helper = scratch.file("commandos-agent")
    XCTAssertEqual(symlink(probeURL.path, helper.path), 0)
    let inner = HelperInvocation(
      subcommand: .statusline, dataRoot: layout.dataFolder.path, socketPath: layout.dataFolder.path + "/s",
      agent: TestAgents.a, command: "echo chained")
    let finished = try relay(invocation(inner.shellCommand(helperPath: helper.path)).arguments, stdin: statusStdin)
    XCTAssertTrue(finished.exitedZero)
    XCTAssertEqual(text(finished.stdout), "")
    XCTAssertEqual(text(finished.stderr), "")
  }

  /// ⟲ No cap and no process group of its own: the helper becomes the user's command (`execve`) —
  /// same pid, same process group — so Claude's abort and timeout reach it exactly as without
  /// CommandOS.
  func testTheCommandRunsInTheHelpersOwnProcess() throws {
    let child = Child(probeURL, ["agent"] + invocation(#"echo "$$ $(ps -o pgid= -p $$ | tr -d ' ')""#).arguments)
    try child.start()
    let group = getpgid(child.pid)
    child.write(statusStdin)
    child.closeStdin()
    let finished = try XCTUnwrap(child.wait(limit: Self.processLimit))
    XCTAssertEqual(text(finished.stdout), "\(child.pid) \(group)\n")
  }

  /// ⟲ I29: the status-line command string, run through `/bin/sh -c` as Claude runs it, brings the
  /// helper path, data root, socket and the user's command through intact — spaces, both quote kinds,
  /// `$` and `;` — and his output is still byte-identical.
  func testAQuotedStatusLineCommandArrivesIntact() throws {
    let odd = #"st 'q' "d" $x;y"#
    let folder = try scratch.folder(odd)
    let helper = folder.appendingPathComponent(#"helper "h" 'p' $z;w"#)
    try Data("#!/bin/sh\nexec '\(probeURL.path)' agent \"$@\"\n".utf8).write(to: helper)
    chmod(helper.path, 0o755)
    let oddLayout = try AgentDataLayout(dataFolder: try scratch.folder("data " + odd))
    try oddLayout.makeAgentFolders(TestAgents.a.agentID)
    let his = #"printf '%s|' "it's" 'a "b"' '$HOME;x' "$(cat | wc -c | tr -d ' ')"; echo "$0""#
    let full = HelperInvocation(
      subcommand: .statusline, dataRoot: oddLayout.dataFolder.path, socketPath: "/private/tmp/" + odd,
      agent: TestAgents.a, command: his)

    let viaShell = try XCTUnwrap(
      try Child.run(Self.shell, ["-c", full.shellCommand(helperPath: helper.path)], stdin: statusStdin,
                    directory: scratch.url, limit: Self.processLimit))
    assertSame(viaShell, try direct(his, stdin: statusStdin), "quoted")
    XCTAssertEqual(lines(of: oddLayout.signalsFile(TestAgents.a.agentID)).count, 1, "the odd data root arrived intact")
  }
  /// ⟲ A crash on the spool thread never skips the exec — a Swift trap in the line builder, or a stack
  /// overflow past even the 16 MB worker stack: the crash handler runs the user's command itself, with
  /// the signal mask the helper started with (the handler's own blocked signal is not passed on).
  func testACrashWhileSpoolingStillRunsTheCommand() throws {
    // His command also reports the signals it starts with blocked: none, as when run directly.
    let command = #"cat; perl -MPOSIX -e 'my $o = POSIX::SigSet->new; sigprocmask(SIG_BLOCK, POSIX::SigSet->new, $o); print "blocked=[", join(",", grep { $o->ismember($_) } 1..31), "]\n"'; exit 3"#
    for input in ["COMMANDOS-TEST-TRAP", "COMMANDOS-TEST-RECURSE 100000"] {
      let stdin = Data(input.utf8)
      let relayed = try relay(invocation(command).arguments, stdin: stdin)
      assertSame(relayed, try direct(command, stdin: stdin), input)
      XCTAssertTrue(text(relayed.stdout).hasSuffix("blocked=[]\n"), "\(input): \(text(relayed.stdout))")
    }
    XCTAssertEqual(lines(of: spool), [], "a crashed builder spools nothing")
  }

  /// ⟲ The spool runs on a large stack: a builder that needs about 2 MB still spools its line.
  func testTheSpoolThreadHasALargeStack() throws {
    let stdin = Data("COMMANDOS-TEST-RECURSE 2000".utf8)
    assertSame(try relay(invocation("cat").arguments, stdin: stdin), try direct("cat", stdin: stdin), "2 MB builder")
    XCTAssertEqual(lines(of: spool).count, 1)
  }

  /// ⟲ Input nested past `JSONDepth.maximum` is spooled unread, and the user's command still gets the
  /// same bytes.
  func testDeeplyNestedInputIsSpooledUnreadAndStillRelayed() throws {
    let deep = Data(("{\"a\":" + String(repeating: "[", count: 300) + String(repeating: "]", count: 300) + "}").utf8)
    assertSame(try relay(invocation("cat").arguments, stdin: deep), try direct("cat", stdin: deep), "deep")
    let line = try JSONDecoder().decode([String: String].self, from: Data(try XCTUnwrap(lines(of: spool).first).utf8))
    XCTAssertEqual(line["stdin_bytes"], "0")
  }
}
