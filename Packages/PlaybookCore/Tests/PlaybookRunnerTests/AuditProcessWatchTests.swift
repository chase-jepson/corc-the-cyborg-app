import CommandOSShell
import Foundation
import XCTest

@_spi(AuditProbe) @testable import PlaybookRunner

/// PP8 #6 (plan §4.4 Working folder, Processes): the root's working folder right after spawn, and
/// banned processes in the tracked tree. Unit level, with a fake process table.
final class AuditProcessWatchTests: XCTestCase {
  private let codexBinary = "/opt/homebrew/Caskroom/codex/0.157.1/codex-aarch64-apple-darwin"
  private let copy = "/private/tmp/commandos-test/repo.worktrees/playbook-security"
  private let root = ProcessStartIdentity(pid: 100, processGroupID: 100, startMicroseconds: 1)

  /// A process table: pid → (working folder, executable path, arguments).
  private final class Table: @unchecked Sendable {
    var processes: [Int32: (cwd: String?, path: String?, arguments: [String]?)] = [:]
    var kills = 0
  }

  private func identity(_ pid: Int32, start: UInt64 = 1) -> ProcessStartIdentity {
    ProcessStartIdentity(pid: pid, processGroupID: pid, startMicroseconds: start)
  }

  private func watch(_ rules: AuditProcessRules, _ table: Table) -> AuditProcessWatch {
    AuditProcessWatch(
      rules: rules, kill: { table.kills += 1 },
      inspector: ProcessInspector(
        identity: { pid in table.processes[pid] == nil ? nil : ProcessStartIdentity(pid: pid, processGroupID: pid, startMicroseconds: 1) },
        workingDirectory: { table.processes[$0]?.cwd },
        executablePath: { table.processes[$0]?.path },
        arguments: { table.processes[$0]?.arguments }))
  }

  private var codexRules: AuditProcessRules {
    AuditProcessRules(
      workingDirectory: copy, bannedExecutableParts: CodexAuditCommand.bannedExecutableParts + ["/private/tmp/h/.codex/plugins/"],
      bannedSubcommands: CodexAuditCommand.bannedSubcommands)
  }

  private func started(cwd: String?) -> (AuditProcessWatch, Table) {
    let table = Table()
    table.processes[100] = (cwd, codexBinary, ["codex", "exec", "--json", "-"])
    let watch = watch(codexRules, table)
    watch.started(root)
    return (watch, table)
  }

  // MARK: - The working folder

  /// ⟲ A root that is not in the copy right after spawn — still suspended — is killed as a breach;
  /// one that is, is left alone.
  func testARootOutsideTheCopyIsKilledRightAfterSpawn() {
    let (inCopy, quiet) = started(cwd: copy)
    XCTAssertNil(inCopy.violation)
    XCTAssertEqual(quiet.kills, 0)

    let (elsewhere, killed) = started(cwd: "/private/tmp/commandos-test/repo")
    XCTAssertEqual(elsewhere.violation, .workingDirectory("/private/tmp/commandos-test/repo"))
    XCTAssertEqual(elsewhere.violation?.isFenceBreach, true)
    XCTAssertEqual(killed.kills, 1)

    let (unreadable, _) = started(cwd: nil)
    XCTAssertEqual(unreadable.violation, .workingDirectory(AuditProcessViolation.unreadable))
  }

  /// ⟲ Review LOW-6: a root whose own executable cannot be read is killed as a breach — the
  /// subcommand rule would otherwise be off with no sign.
  func testARootWhoseExecutableCannotBeReadIsKilled() {
    let table = Table()
    table.processes[100] = (copy, nil, ["codex", "exec"])
    let watch = watch(codexRules, table)

    watch.started(root)

    XCTAssertEqual(watch.violation, .rootExecutableUnreadable)
    XCTAssertEqual(watch.violation?.isFenceBreach, true)
    XCTAssertEqual(table.kills, 1)
    let noSubcommands = AuditProcessRules(workingDirectory: copy, bannedExecutableParts: ["node_repl"], bannedSubcommands: [])
    let other = Table()
    other.processes[100] = (copy, nil, nil)
    let quiet = self.watch(noSubcommands, other)
    quiet.started(root)
    XCTAssertNil(quiet.violation, "only the subcommand rule needs the root's executable")
  }

  // MARK: - Banned processes

  /// ⟲ A descendant whose executable is a turned-off tool (computer use, node REPL, a browser,
  /// ChatGPT, a Codex plugin) is killed as a breach.
  func testABannedExecutableInTheTreeIsKilled() {
    let banned = [
      "/Applications/Codex Computer Use.app/Contents/MacOS/SkyComputerUseClient",
      "/private/tmp/h/.codex/node_repl/bin/node_repl",
      "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
      "/Applications/ChatGPT.app/Contents/MacOS/ChatGPT",
      "/private/tmp/h/.codex/plugins/cache/x/bin/server",
      "/private/tmp/h/.codex/cua_node/bin/node",
    ]
    for path in banned {
      let (watch, table) = started(cwd: copy)
      table.processes[501] = (copy, path, [path])
      watch.recorded([identity(501)])
      XCTAssertEqual(watch.violation, .bannedProcess(path), path)
      XCTAssertEqual(watch.violation?.isFenceBreach, true)
      XCTAssertEqual(table.kills, 1, path)
    }
  }

  /// ⟲ The CLI's own binary started as `app-server`, `remote-control` or `mcp-server` is killed.
  func testTheCLIsOwnBannedSubcommandIsKilled() {
    for subcommand in ["app-server", "remote-control", "mcp-server"] {
      let (watch, table) = started(cwd: copy)
      table.processes[502] = (copy, codexBinary, ["codex", subcommand, "--listen", "stdio://"])
      watch.recorded([identity(502)])
      XCTAssertEqual(watch.violation, .bannedProcess("\(codexBinary) \(subcommand)"), subcommand)
      XCTAssertEqual(table.kills, 1)
    }
  }

  /// ⟲ A descendant recorded as something harmless (Codex's `sandbox-exec` wrapper) that later
  /// execs a banned binary in the same pid is caught by the re-check, and a gone one is dropped.
  func testADescendantThatExecsABannedBinaryLaterIsCaughtOnRecheck() {
    let (watch, table) = started(cwd: copy)
    table.processes[520] = (copy, "/usr/bin/sandbox-exec", ["sandbox-exec", "-p", "(version 1)", "/bin/zsh"])
    table.processes[521] = (copy, "/bin/zsh", ["zsh", "-lc", "ls"])
    watch.recorded([identity(520), identity(521)])
    XCTAssertNil(watch.violation)

    table.processes[521] = nil
    table.processes[520] = (copy, "/private/tmp/h/.codex/node_repl/bin/node_repl", ["node_repl"])
    watch.recheck()

    XCTAssertEqual(watch.violation, .bannedProcess("/private/tmp/h/.codex/node_repl/bin/node_repl"))
    XCTAssertEqual(table.kills, 1)
  }

  /// Claude's runs start no re-check at all.
  func testOnlyRulesWithBannedProcessesRecheck() {
    XCTAssertFalse(AuditProcessRules.none.needsRechecks)
    XCTAssertTrue(codexRules.needsRechecks)
  }

  /// An audit may search for these words: only the executable is matched, and only the CLI's own
  /// binary's first argument (its arg0 helpers pass the agent's command after it).
  func testAWordInACommandIsNoBannedProcess() {
    let (watch, table) = started(cwd: copy)
    table.processes[503] = (copy, "/bin/zsh", ["/bin/zsh", "-lc", "rg 'Computer Use|node_repl|Chrome|app-server' ."])
    table.processes[504] = (copy, "/usr/bin/grep", ["grep", "-rn", "app-server", "."])
    table.processes[505] = (copy, codexBinary, ["codex-execve-wrapper", "rg", "app-server"])
    table.processes[506] = (copy, codexBinary, ["codex", "exec", "--json", "-"])
    watch.recorded([identity(503), identity(504), identity(505), identity(506)])
    XCTAssertNil(watch.violation)
    XCTAssertEqual(table.kills, 0)
  }

  /// A process that is gone, or whose pid now has another start time, is not judged.
  func testAGoneOrReusedProcessIsNotJudged() {
    let (watch, table) = started(cwd: copy)
    watch.recorded([identity(507)])
    table.processes[508] = (copy, "/Applications/ChatGPT.app/Contents/MacOS/ChatGPT", nil)
    watch.recorded([identity(508, start: 99)])
    XCTAssertNil(watch.violation)
    XCTAssertEqual(table.kills, 0)
  }

  /// After the first violation nothing else is judged or killed again.
  func testOnlyTheFirstViolationCounts() {
    let (watch, table) = started(cwd: "/private/tmp/elsewhere")
    table.processes[509] = (copy, "/Applications/ChatGPT.app/Contents/MacOS/ChatGPT", nil)
    watch.recorded([identity(509)])
    XCTAssertEqual(watch.violation, .workingDirectory("/private/tmp/elsewhere"))
    XCTAssertEqual(table.kills, 1)
  }

  /// Claude's rules are none (its init attests the folder; its children stay in its group): today's
  /// behavior, nothing judged.
  func testClaudeHasNoProcessRules() {
    let table = Table()
    table.processes[100] = ("/private/tmp/elsewhere", "/bin/claude", ["claude"])
    table.processes[510] = (copy, "/Applications/ChatGPT.app/Contents/MacOS/ChatGPT", nil)
    let watch = watch(.none, table)
    watch.started(root)
    watch.recorded([identity(510)])
    XCTAssertNil(watch.violation)
    XCTAssertEqual(table.kills, 0)
    let claude = AuditAttestation.claudeInit(
      ClaudeInitExpectation(model: "opus", tools: [], pinnedMinorVersions: [], workingDirectory: copy))
    XCTAssertEqual(claude.processRules, .none)
  }

  // MARK: - The live readers

  /// The live inspector reads this process's own working folder, executable and arguments.
  func testTheLiveInspectorReadsAProcess() throws {
    let me = getpid()
    let inspector = ProcessInspector.live
    XCTAssertEqual(inspector.workingDirectory(me), AuditCommandBuilder.realPath(FileManager.default.currentDirectoryPath))
    let path = try XCTUnwrap(inspector.executablePath(me))
    XCTAssertTrue(path.hasPrefix("/"), path)
    XCTAssertEqual(inspector.arguments(me), CommandLine.arguments)
    XCTAssertEqual(inspector.identity(me), ProcessStartIdentity.read(pid: me))
    XCTAssertNil(inspector.executablePath(-1))
    XCTAssertNil(inspector.arguments(-1))
  }

  /// `KERN_PROCARGS2`'s layout: argc, the exec path, NUL padding, the arguments, then the
  /// environment (never read as an argument).
  func testTheArgumentsAreParsedFromTheKernelsLayout() {
    var bytes: [UInt8] = []
    withUnsafeBytes(of: Int32(3)) { bytes += $0 }
    bytes += Array("/bin/zsh".utf8) + [0, 0, 0, 0]
    for argument in ["zsh", "-lc", "rg x ."] { bytes += Array(argument.utf8) + [0] }
    bytes += Array("PATH=/usr/bin".utf8) + [0]
    let arguments = bytes.withUnsafeBytes { ProcessInspector.arguments(fromProcessArguments: $0) }
    XCTAssertEqual(arguments, ["zsh", "-lc", "rg x ."])
    XCTAssertNil([UInt8](repeating: 0, count: 2).withUnsafeBytes { ProcessInspector.arguments(fromProcessArguments: $0) })
  }
}
