import AgentSignalsCore
import CommandOSShell
import Darwin
import Foundation
import SessionAllocation
import SessionRotation
import XCTest
@testable import OrchestrationCore

/// Core-three F3 #2 (I4, A22): what holds a rotation back — a background process under the CLI, or the
/// git index lock of the agent's folder (main or Own copy).
final class ProtectedOperationScanTests: XCTestCase {
  private var scratch: URL!

  override func setUpWithError() throws {
    scratch = URL(fileURLWithPath: "/private/tmp").appendingPathComponent("commandos-f3-scan-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: scratch)
  }

  // MARK: The process tree

  /// One turn open since long before any CLI here started: every birth is inside a turn, so the other rules alone decide.
  private static let inATurn = AgentTurnWindows([AgentTurnWindows.Window(start: .distantPast, end: nil)])
  /// A pane's records with no turn yet (lane-mark8 item 2): every birth is before the agent's first prompt, between turns, so the CLI's own. `AgentTurnWindows.none` is no
  /// record at all, where every birth is the agent's work, as on main.
  private static let beforeAnyTurn = AgentTurnWindows()

  /// `micro` (microseconds since 1970, as a start time reads) as a date.
  private static func date(_ micro: UInt64) -> Date { Date(timeIntervalSince1970: Double(micro) / 1_000_000) }

  /// One finished turn, by start times.
  private static func turn(from start: UInt64, to end: UInt64) -> AgentTurnWindows.Window {
    AgentTurnWindows.Window(start: date(start), end: date(end))
  }

  /// The session's first turn, still open, from its first prompt at `start` (a start time): a child the CLI started before it, in its first 15 s, is a startup child (lane-mark11
  /// item 1); every later birth is inside a turn, so the other rules alone decide.
  private static func openTurn(since start: UInt64) -> AgentTurnWindows {
    AgentTurnWindows([AgentTurnWindows.Window(start: date(start), end: nil)])
  }

  /// ⟲ A22, from a snapshot fixture: the CLI's startup children (MCP servers, startup git) and the
  /// helper are its own; a later child, with what it started, is a background process.
  func testOnlyLaterChildrenOfTheCLIAreBackgroundProcesses() {
    let start: UInt64 = 1_000_000_000
    let snapshot = [
      entry(100, parent: 1, at: start, "claude"),
      entry(101, parent: 100, at: start + 2_000_000, "node"),  // an MCP server at startup
      entry(102, parent: 101, at: start + 2_100_000, "python3"),  // what that server started
      entry(103, parent: 100, at: start + 3_000_000, "git"),  // startup git
      entry(104, parent: 100, at: start + 600_000_000, "commandos-agent"),  // a hook run, later
      entry(105, parent: 104, at: start + 600_100_000, "sh"),
      entry(106, parent: 100, at: start + 900_000_000, "zsh"),  // a Bash tool command
      entry(107, parent: 106, at: start + 900_100_000, "npm"),
    ]

    let found = ProtectedOperationScan.backgroundProcesses(in: snapshot, root: 100, turns: Self.openTurn(since: start + 10_000_000))

    XCTAssertEqual(found.map(\.pid), [106, 107])
    XCTAssertEqual(found.map(\.name), ["zsh", "npm"])
    XCTAssertEqual(Set(found.map(\.kind)), [.process])
  }

  /// ⟲ C0b delta 6 (A22): Codex starts `codex-code-mode-host` at its first `exec` tool call — long after
  /// its startup — as a direct child of the pane root, and keeps it until the pane ends
  /// (`codex/c0b-process-and-end.json`). It is the CLI's own: no Rotate Anyway for every Codex pane
  /// that ran a tool. Matched narrowly: only that name, only a direct child of a `codex` root; what it
  /// starts is still a background process.
  func testCodexsCodeModeHostIsTheCLIsOwn() {
    let start: UInt64 = 1_000_000_000
    let bin = "/opt/homebrew/Caskroom/codex/0.157.1/bin"
    let snapshot = [
      entry(200, parent: 1, at: start, "codex", in: bin),
      entry(201, parent: 200, at: start + 1_090_000, "commandos-agent"),  // the MCP server at startup
      entry(202, parent: 200, at: start + 75_100_000, "codex-code-mode-host", in: bin),  // the first exec, 75 s in
      entry(203, parent: 202, at: start + 80_000_000, "node"),  // something the host started
      entry(204, parent: 200, at: start + 90_000_000, "zsh"),  // a command the agent runs
    ]

    let found = ProtectedOperationScan.backgroundProcesses(in: snapshot, root: 200, turns: Self.inATurn)

    XCTAssertEqual(found.map(\.pid), [203, 204])
  }

  /// ⟲ The same name anywhere else is no exception: under a Claude root, deeper under Codex (a Codex
  /// the agent runs from a shell), or from another folder than the root's (review-cxw L5), or with a
  /// folder that couldn't be read.
  func testACodeModeHostElsewhereIsABackgroundProcess() {
    let start: UInt64 = 1_000_000_000
    let bin = "/opt/homebrew/Caskroom/codex/0.157.1/bin"
    let underClaude = [
      entry(300, parent: 1, at: start, "claude", in: bin),
      entry(301, parent: 300, at: start + 90_000_000, "codex-code-mode-host", in: bin),
    ]
    let deeper = [
      entry(400, parent: 1, at: start, "codex", in: bin),
      entry(401, parent: 400, at: start + 90_000_000, "zsh"),
      entry(402, parent: 401, at: start + 91_000_000, "codex", in: bin),
      entry(403, parent: 402, at: start + 95_000_000, "codex-code-mode-host", in: bin),
    ]
    let elsewhere = [
      entry(500, parent: 1, at: start, "codex", in: bin),
      entry(501, parent: 500, at: start + 90_000_000, "codex-code-mode-host", in: "/private/tmp/agent-work"),
      entry(502, parent: 500, at: start + 91_000_000, "codex-code-mode-host"),
    ]

    XCTAssertEqual(ProtectedOperationScan.backgroundProcesses(in: underClaude, root: 300, turns: Self.inATurn).map(\.pid), [301])
    XCTAssertEqual(ProtectedOperationScan.backgroundProcesses(in: deeper, root: 400, turns: Self.inATurn).map(\.pid), [401, 402, 403])
    XCTAssertEqual(ProtectedOperationScan.backgroundProcesses(in: elsewhere, root: 500, turns: Self.inATurn).map(\.pid), [501, 502])
  }

  // MARK: Claude's own sleep inhibitor (lane-proc R2a)

  private static let inhibitor = ["caffeinate", "-i", "-t", "300"]
  /// The system's own `caffeinate` lives here.
  private static let system = "/usr/bin"

  /// ⟲ Headed QA 2026-10-11: Claude starts `caffeinate -i -t 300` for itself at every turn — a direct child
  /// in its own process group, minutes after its start. It is the CLI's own helper: it holds nothing. A
  /// Bash-tool command beside it still does.
  func testClaudesOwnSleepInhibitorIsNotTheSessionsWork() {
    let start: UInt64 = 1_000_000_000
    let snapshot = [
      entry(100, parent: 1, at: start, "claude.exe", group: 100),
      entry(101, parent: 100, at: start + 600_000_000, "caffeinate", in: Self.system, group: 100, arguments: Self.inhibitor),
      entry(102, parent: 100, at: start + 601_000_000, "zsh", group: 102),  // a Bash tool command
      entry(103, parent: 102, at: start + 601_100_000, "npm", group: 102),
    ]

    let found = ProtectedOperationScan.backgroundProcesses(in: snapshot, root: 100, turns: Self.inATurn)

    XCTAssertEqual(found.map(\.pid), [102, 103])
    XCTAssertEqual(ProtectedOperationScan.helpersInFlight(in: snapshot, root: 100, turns: Self.beforeAnyTurn).map(\.pid), [102], "the inhibitor was waited for")
  }

  /// ⟲ Inside a turn, a `caffeinate` the agent ran still holds, as on main: under a Bash-tool shell, `exec`ed by that shell (a direct child, in the shell's own group), or one whose
  /// group can't be read. So does a direct child in the CLI's own group that isn't its sleep inhibitor — with a command to run, other arguments, none read, or another executable —
  /// and a server a turn started, with what it starts: the group says nothing of who started it (lane-mark6 item 1). Born before any turn, each is the CLI's own, and a rotation waits
  /// for it (`helpersInFlight`; lane-mark8 item 2 step 7: with no record at all it would be the agent's work). Only the real sleep inhibitor is neither: it lives as long as Claude keeps
  /// the Mac awake.
  func testACaffeinateTheAgentRanStillHolds() {
    let start: UInt64 = 1_000_000_000
    let late = start + 600_000_000
    let root = entry(100, parent: 1, at: start, "claude.exe", group: 100)
    func found(_ entries: [ProcessSnapshotEntry]) -> [Int32] {
      ProtectedOperationScan.backgroundProcesses(in: [root] + entries, root: 100, turns: Self.inATurn).compactMap(\.pid)
    }
    func waited(_ entries: [ProcessSnapshotEntry]) -> [Int32] {
      ProtectedOperationScan.helpersInFlight(in: [root] + entries, root: 100, turns: Self.beforeAnyTurn).compactMap(\.pid)
    }

    let own = [entry(101, parent: 100, at: late, "caffeinate", in: Self.system, group: 100, arguments: Self.inhibitor)]
    XCTAssertEqual(found(own), [])
    XCTAssertEqual(waited(own), [], "the CLI's own sleep inhibitor was waited for")
    let underAShell = [
      entry(110, parent: 100, at: late, "zsh", group: 110),
      entry(111, parent: 110, at: late + 1, "caffeinate", in: Self.system, group: 110, arguments: Self.inhibitor),
    ]
    XCTAssertEqual(found(underAShell), [110, 111], "under a Bash-tool shell")
    XCTAssertEqual(waited(underAShell), [110], "a shell born before any turn")
    let execed = [entry(120, parent: 100, at: late, "caffeinate", in: Self.system, group: 120, arguments: Self.inhibitor)]
    XCTAssertEqual(found(execed), [120], "its shell exec'ed it: a direct child, in a group of its own")
    XCTAssertEqual(waited(execed), [120])
    let unread = [entry(150, parent: 100, at: late, "caffeinate", in: Self.system, arguments: Self.inhibitor)]
    XCTAssertEqual(found(unread), [150], "its group couldn't be read")
    XCTAssertEqual(waited(unread), [150])

    let underAServer = [
      entry(112, parent: 100, at: late, "node", group: 100),
      entry(113, parent: 112, at: late + 1, "caffeinate", in: Self.system, group: 100, arguments: Self.inhibitor),
    ]
    XCTAssertEqual(found(underAServer), [112, 113], "a server a turn started, in the CLI's group, with what it starts")
    XCTAssertEqual(waited(underAServer), [112])
    let otherArguments: [[String]] = [
      ["caffeinate", "-i", "make", "build"], ["caffeinate", "-i", "-t", "300", "make"], ["caffeinate", "-i", "-t"],
      ["caffeinate", "-s", "-t", "300"], ["caffeinate", "-i", "-t", "30s"], ["caffeinate", "-i", "-t", ""],
      ["caffeinate", "-i", "-w", "300"], ["/tmp/work/caffeinate-all", "-i", "-t", "300"], ["caffeinate"], [],
    ]
    for arguments in otherArguments {
      let child = [entry(130, parent: 100, at: late, "caffeinate", in: Self.system, group: 100, arguments: arguments)]
      XCTAssertEqual(found(child), [130], "not the sleep inhibitor: \(arguments)")
      XCTAssertEqual(waited(child), [130], "not the sleep inhibitor: \(arguments)")
    }
    let noArguments = [entry(140, parent: 100, at: late, "caffeinate", in: Self.system, group: 100)]
    XCTAssertEqual(found(noArguments), [140], "its arguments couldn't be read")
    XCTAssertEqual(waited(noArguments), [140])
    let lookalike = [entry(160, parent: 100, at: late, "caffeinate-like", in: Self.system, group: 100, arguments: Self.inhibitor)]
    XCTAssertEqual(found(lookalike), [160], "another executable with those arguments")
    XCTAssertEqual(waited(lookalike), [160])
  }

  /// ⟲ review-proc LOW-1 (its probe Oa): only the system's own `/usr/bin/caffeinate` is the CLI's sleep helper, which nothing holds on and no rotation waits for. The same shape from
  /// another folder — a `caffeinate` in a project's `node_modules/.bin`, say — or one whose path the scan couldn't read is any other direct child: work inside a turn, and the CLI's
  /// own, waited for, before any.
  func testACaffeinateFromAnotherFolderIsWaitedFor() {
    let start: UInt64 = 1_000_000_000
    let late = start + 600_000_000
    func read(in folder: String?, _ arguments: [String] = Self.inhibitor) -> (found: [Int32], waited: [Int32]) {
      let root = entry(100, parent: 1, at: start, "claude.exe", in: "/opt/claude/bin", group: 100)
      let child = entry(130, parent: 100, at: late, "caffeinate", in: folder, group: 100, arguments: arguments)
      return (
        ProtectedOperationScan.backgroundProcesses(in: [root, child], root: 100, turns: Self.inATurn).compactMap(\.pid),
        ProtectedOperationScan.helpersInFlight(in: [root, child], root: 100, turns: Self.beforeAnyTurn).compactMap(\.pid)
      )
    }

    XCTAssertEqual(read(in: Self.system).waited, [], "the system's own")
    XCTAssertEqual(read(in: Self.system).found, [], "the system's own")
    let project = "/private/tmp/project/node_modules/.bin"
    XCTAssertEqual(read(in: project).waited, [130], "another binary named caffeinate")
    XCTAssertEqual(read(in: project, ["\(project)/caffeinate", "-i", "-t", "300"]).waited, [130], "with its own path as argv[0]")
    XCTAssertEqual(read(in: project, ["/usr/bin/caffeinate", "-i", "-t", "300"]).waited, [130], "argv[0] is no proof of the file")
    XCTAssertEqual(read(in: "/usr/bin/extra").waited, [130])
    XCTAssertEqual(read(in: "/usr/local/bin").waited, [130])
    XCTAssertEqual(read(in: nil).waited, [130], "its path couldn't be read")
    for folder in [project, "/usr/bin/extra", "/usr/local/bin", nil] {
      XCTAssertEqual(read(in: folder).found, [130], "inside a turn: \(String(describing: folder))")
    }
  }

  /// A path as `argv[0]` is still the inhibitor (its last part is the name). It starts nothing of its own, so what runs under one is walked, as on main.
  func testWhatTheInhibitorStartsIsWalked() {
    let start: UInt64 = 1_000_000_000
    let snapshot = [
      entry(100, parent: 1, at: start, "claude.exe", group: 100),
      entry(
        101, parent: 100, at: start + 600_000_000, "caffeinate", in: Self.system, group: 100,
        arguments: ["/usr/bin/caffeinate", "-i", "-t", "45"]),
      entry(102, parent: 101, at: start + 601_000_000, "make", group: 100),
    ]

    for turns in [Self.inATurn, .none] {
      XCTAssertEqual(ProtectedOperationScan.backgroundProcesses(in: snapshot, root: 100, turns: turns).map(\.pid), [102])
      XCTAssertEqual(ProtectedOperationScan.helpersInFlight(in: snapshot, root: 100, turns: turns).map(\.pid), [])
    }
  }

  // MARK: The agent's work and the CLI's own, by when each was born (lane-mark6 item 1)

  private static let u6Start: UInt64 = 1_000_000_000
  /// U6's turn: from its prompt to its `Stop` line (the earliest word of its end).
  private static let u6TurnStart = u6Start + 500_000_000
  private static let u6TurnEnd = u6Start + 900_000_000
  private static let u6Turns = AgentTurnWindows([turn(from: u6TurnStart, to: u6TurnEnd)])

  /// U6's tree, as headed-89 and headed-mark saw it live: a job Claude's Bash tool runs in the background (`sleep` under its `zsh`, which leads a session of its own), born mid-turn,
  /// and the owner's Claude Stop hook (`node` → a nested `claude.exe` → an MCP server), born at `hookBorn`. Claude 2.1.318 starts the hook as the leader of a session of its own
  /// (`hookGroup` nil); older ones ran it in the CLI's own group (92_000).
  private static func u6(hookGroup: Int32?, hookBorn: UInt64 = u6TurnEnd + 100_000) -> [ProcessSnapshotEntry] {
    func entry(_ pid: Int32, _ parent: Int32, _ at: UInt64, _ name: String, _ group: Int32?) -> ProcessSnapshotEntry {
      ProcessSnapshotEntry(pid: pid, parent: parent, startMicroseconds: at, name: name, processGroup: group)
    }
    let group = hookGroup ?? 93_001
    return [
      entry(92_000, 1, u6Start, "claude.exe", 92_000),
      entry(92_100, 92_000, u6Start + 2_000_000, "node", 92_000),  // an MCP server at startup
      entry(92_734, 92_000, u6TurnStart + 100_000_000, "zsh", 92_734),
      entry(92_741, 92_734, u6TurnStart + 100_001_000, "sleep", 92_734),
      entry(93_001, 92_000, hookBorn, "node", group),
      entry(93_002, 93_001, hookBorn + 100_000, "claude.exe", group),
      entry(93_003, 93_002, hookBorn + 200_000, "node", group),
    ]
  }

  /// ⟲ Mutants "the group makes the helper" and "every direct child is work": the hook born at the turn's end is the CLI's own with all it started, whichever group it is in. It holds
  /// nothing and no banner names it: only the Bash-tool job born mid-turn is a background process. The rotation waits for the hook by its top process. The startup MCP server is waited
  /// for by no one.
  func testTheU6HookIsTheCLIsOwnAndTheBashToolJobStillHolds() {
    for group: Int32? in [nil, 92_000] {
      let snapshot = Self.u6(hookGroup: group)
      let note = "hook group \(String(describing: group))"

      XCTAssertEqual(ProtectedOperationScan.backgroundProcesses(in: snapshot, root: 92_000, turns: Self.u6Turns).map(\.pid), [92_734, 92_741], note)
      let waited = ProtectedOperationScan.helpersInFlight(in: snapshot, root: 92_000, turns: Self.u6Turns)
      XCTAssertEqual(waited.map(\.pid), [93_001], note)
      XCTAssertEqual(waited.map(\.name), ["node"], note)
      XCTAssertEqual(ProtectedOperationScan.ownGit(in: snapshot, root: 92_000, turns: Self.u6Turns), [], "no git, nothing listed")
    }
  }

  /// What the scan reads of U6's tree with its second direct child born `seconds` before the turn's end, by the default margin of `provider`'s turns.
  private func readU6(bornBeforeTheEnd seconds: Double, provider: Provider?) -> (found: [Int32], waited: [Int32], stopPhase: [Int32]) {
    let born = UInt64(Int64(Self.u6TurnEnd) - Int64(seconds * 1_000_000))
    let snapshot = Self.u6(hookGroup: nil, hookBorn: born)
    let turns = AgentTurnWindows(Self.u6Turns.windows, provider: provider)
    return (
      ProtectedOperationScan.backgroundProcesses(in: snapshot, root: 92_000, turns: turns).compactMap(\.pid),
      ProtectedOperationScan.helpersInFlight(in: snapshot, root: 92_000, turns: turns).compactMap(\.pid),
      ProtectedOperationScan.stopPhase(in: snapshot, root: 92_000, turns: turns).compactMap(\.pid)
    )
  }

  /// ⟲ lane-mark8 item 2 step 6 (review-mark round 2 R3), lane-mark9 items 1 and 5, mutants "the margin is the CLI's own" and "no reach before the end": on Codex a direct child born
  /// 1.5 s or 0.6 s before the turn's end, outside every call record, is the agent's work: a turn is the agent's to its end. One born from 0.5 s before the end to 2 s after it is
  /// `notify`, a hook: waited for, and in the Stop phase (whose margin is 1 s). Later, it is the CLI's own from between turns: waited for, and no hook of the Stop phase. While the
  /// turn runs, everything born since its start is work.
  func testCodexsTurnIsTheAgentsToItsEnd() {
    XCTAssertEqual(ProtectedOperationScan.codexTurnEndLag, 1)
    XCTAssertEqual(AgentTurnWindows.codexHookReach, AgentTurnWindows.HookReach(before: 0.5, after: 2))
    for seconds in [1.5, 0.6] {
      XCTAssertEqual(readU6(bornBeforeTheEnd: seconds, provider: .codex).found, [92_734, 92_741, 93_001, 93_002, 93_003], "\(seconds) s before the end")
      XCTAssertEqual(readU6(bornBeforeTheEnd: seconds, provider: .codex).waited, [], "\(seconds) s before the end")
    }
    for (seconds, isHook) in [(0.5, true), (0.3, true), (0, true), (-1, true), (-1.9, true), (-3, false), (-60, false)] {
      let read = readU6(bornBeforeTheEnd: seconds, provider: .codex)
      XCTAssertEqual(read.found, [92_734, 92_741], "\(seconds) s before the end")
      XCTAssertEqual(read.waited, [93_001], "\(seconds) s before the end")
      XCTAssertEqual(read.stopPhase, isHook ? [93_001] : [], "\(seconds) s before the end")
    }
    let open = AgentTurnWindows([AgentTurnWindows.Window(start: Self.date(Self.u6TurnStart), end: nil)], provider: .codex)
    let running = ProtectedOperationScan.backgroundProcesses(in: Self.u6(hookGroup: nil), root: 92_000, turns: open)
    XCTAssertEqual(running.compactMap(\.pid), [92_734, 92_741, 93_001, 93_002, 93_003], "a turn that still runs")
  }

  /// ⟲ lane-mark7 item 1, lane-mark8 item 2, lane-mark9 item 1, mutants "no hook reach" and "the margin is the CLI's own": on Claude a birth within 1 s of a turn's end is a hook
  /// (headed-mark: every Stop hook born from 20 ms before Corc's Stop helper to 1 ms after it). A hook born at Stop − 0.02 s, or 0.5 s after it, is the CLI's own: never listed as
  /// work, waited for, and in the Stop phase (whose margin is 2 s). One at Stop − 1.9 s or − 3 s, outside any tool call and any stamp's reach, is the agent's work, as the dev server
  /// an agent starts before a one-line reply is: listed, held, and the mark's to stop. Before lane-mark9 the one at − 1.9 s was the CLI's own between turns, which retire ended unasked.
  func testClaudesTurnIsTheAgentsToItsEnd() {
    XCTAssertEqual(ProtectedOperationScan.claudeTurnEndLag, 2)
    XCTAssertEqual(ProtectedOperationScan.turnEndLag(for: .claude), 2)
    XCTAssertEqual(ProtectedOperationScan.turnEndLag(for: .codex), 1)
    XCTAssertEqual(ProtectedOperationScan.turnEndLag(for: nil), 2)
    for seconds in [0.02, -0.5] {
      let read = readU6(bornBeforeTheEnd: seconds, provider: .claude)
      XCTAssertEqual(read.found, [92_734, 92_741], "\(seconds) s before the end")
      XCTAssertEqual(read.waited, [93_001], "\(seconds) s before the end")
      XCTAssertEqual(read.stopPhase, [93_001], "\(seconds) s before the end")
    }
    for seconds in [1.9, 3] {
      let job = readU6(bornBeforeTheEnd: seconds, provider: .claude)
      XCTAssertEqual(job.found, [92_734, 92_741, 93_001, 93_002, 93_003], "\(seconds) s before the end: the agent's work")
      XCTAssertEqual(job.waited, [], "\(seconds) s before the end")
      XCTAssertEqual(job.stopPhase, [], "\(seconds) s before the end")
    }
  }

  /// ⟲ lane-mark7 item 2, mutant "no tool calls": on Claude, a background job (`zsh` → `node`, a session of its own) that the agent's Bash call starts at Stop − 0.5 s, inside that
  /// call's window (`PreToolUse` at Stop − 0.6 s to `PostToolUse` at Stop − 0.45 s), is the agent's work: listed, so it holds below the mark and the mark's begin list may stop it.
  /// The owner's Stop hook born at Stop − 0.02 s is the CLI's own: waited for, and in the Stop phase. A job born at Stop − 1 s outside every tool call is the CLI's own too: the
  /// stall side. A turn with no tool call reads as item 1 alone.
  func testAJobBornInsideABashCallIsWorkInTheTurnsLastTwoSeconds() {
    let end = Self.u6TurnEnd
    func before(_ seconds: Double) -> UInt64 { UInt64(Int64(end) - Int64(seconds * 1_000_000)) }
    func entry(_ pid: Int32, _ parent: Int32, _ at: UInt64, _ name: String, _ group: Int32) -> ProcessSnapshotEntry {
      ProcessSnapshotEntry(pid: pid, parent: parent, startMicroseconds: at, name: name, processGroup: group)
    }
    let snapshot = [
      entry(92_000, 1, Self.u6Start, "claude.exe", 92_000),
      entry(92_100, 92_000, Self.u6Start + 2_000_000, "node", 92_000),  // an MCP server at startup
      entry(94_001, 92_000, before(0.5), "zsh", 94_001),  // the Bash call's job: `npm run dev &`
      entry(94_002, 94_001, before(0.5) + 1_000, "node", 94_001),
      entry(93_001, 92_000, before(0.02), "node", 93_001),  // the owner's Stop hook
      entry(95_001, 92_000, before(1), "zsh", 95_001),  // born outside every tool call
    ]
    let bash = AgentTurnWindows.ToolCall(start: Self.date(before(0.6)), end: Self.date(before(0.45)))
    let turns = AgentTurnWindows(
      [AgentTurnWindows.Window(start: Self.date(Self.u6TurnStart), end: Self.date(end), toolCalls: [bash])], provider: .claude)

    XCTAssertEqual(ProtectedOperationScan.backgroundProcesses(in: snapshot, root: 92_000, turns: turns).compactMap(\.pid), [94_001, 94_002])
    XCTAssertEqual(ProtectedOperationScan.helpersInFlight(in: snapshot, root: 92_000, turns: turns).compactMap(\.pid), [93_001, 95_001])
    XCTAssertEqual(ProtectedOperationScan.stopPhase(in: snapshot, root: 92_000, turns: turns).compactMap(\.pid), [93_001, 95_001])

    let noCall = AgentTurnWindows([AgentTurnWindows.Window(start: Self.date(Self.u6TurnStart), end: Self.date(end))], provider: .claude)
    XCTAssertEqual(ProtectedOperationScan.backgroundProcesses(in: snapshot, root: 92_000, turns: noCall), [], "no call: the last 2 s are the CLI's")
  }

  /// ⟲ (f) lane-mark8 item 2 step 8, mutant "an unplaced birth is the CLI's own" (lane-mark6's rule, which this replaces): where Corc has no record, a birth is the agent's work, as on
  /// main. It holds below the mark, the banner names it, and only a begin list at the mark stops it. No record at all (`none`), a birth before the oldest turn kept once older ones
  /// were dropped, and a birth in a turn stopped with Esc (Claude writes no `Stop`: the next prompt left that turn out) are all listed, and none is waited for. So an Esc-interrupted
  /// turn's dev server is the mark's to stop again (review-mark round 2, attack 2). A birth before the first turn of a pane Corc recorded from its start is between turns: the CLI's own.
  func testABirthCorcHasNoRecordForIsTheAgentsWork() {
    let snapshot = Self.u6(hookGroup: nil)
    let everyone: [Int32] = [92_734, 92_741, 93_001, 93_002, 93_003]
    let dropped = AgentTurnWindows((0...AgentTurnWindows.limit).map { index in
      Self.turn(from: Self.u6TurnEnd + UInt64(10 + index * 2) * 1_000_000, to: Self.u6TurnEnd + UInt64(11 + index * 2) * 1_000_000)
    })
    let interrupted = [
      AgentSignal(generation: 1, at: Self.date(Self.u6TurnStart), kind: .promptSubmitted(promptID: "p1", markers: [])),
      AgentSignal(generation: 1, at: Self.date(Self.u6TurnEnd + 50_000_000), kind: .promptSubmitted(promptID: "p2", markers: [])),
      AgentSignal(generation: 1, at: Self.date(Self.u6TurnEnd + 60_000_000), kind: .turnEnded(TurnEnd(promptID: "p2"))),
    ].reduce(AgentInputStateMachine(subscription: .claudePersonal, generation: 1)) { $0.applying($1) }.turnWindows
    for (name, turns) in [("no record", AgentTurnWindows.none), ("before the oldest turn kept", dropped), ("an interrupted turn", interrupted)] {
      XCTAssertEqual(ProtectedOperationScan.backgroundProcesses(in: snapshot, root: 92_000, turns: turns).compactMap(\.pid), everyone, name)
      XCTAssertEqual(ProtectedOperationScan.helpersInFlight(in: snapshot, root: 92_000, turns: turns), [], name)
    }
    let firstTurnLater = AgentTurnWindows([Self.turn(from: Self.u6TurnEnd + 50_000_000, to: Self.u6TurnEnd + 60_000_000)])
    XCTAssertEqual(ProtectedOperationScan.backgroundProcesses(in: snapshot, root: 92_000, turns: firstTurnLater), [], "before the first prompt")
    XCTAssertEqual(ProtectedOperationScan.helpersInFlight(in: snapshot, root: 92_000, turns: firstTurnLater).compactMap(\.pid), [92_734, 93_001])
  }

  /// ⟲ (c) A hook born at the end of the turn before, still running while the next turn runs (the handoff request's turn), is the CLI's own: no look lists it as work, so no begin
  /// list at the mark ever has it, and the rotation waits for it. A job that next turn starts is work.
  func testAHookFromTheTurnBeforeIsTheCLIsOwn() {
    let firstEnd = Self.u6TurnStart - 60_000_000
    let turns = AgentTurnWindows([Self.turn(from: Self.u6Start + 30_000_000, to: firstEnd), Self.turn(from: Self.u6TurnStart, to: Self.u6TurnEnd)])
    let snapshot = Self.u6(hookGroup: nil, hookBorn: firstEnd + 200_000)

    XCTAssertEqual(ProtectedOperationScan.backgroundProcesses(in: snapshot, root: 92_000, turns: turns).map(\.pid), [92_734, 92_741])
    XCTAssertEqual(ProtectedOperationScan.helpersInFlight(in: snapshot, root: 92_000, turns: turns).map(\.pid), [93_001])
  }

  /// ⟲ (b) and the tripwire's end, mutant "a shell in the CLI's group is its own": a shell is read by when it was born, never by its group or its name. A `zsh` in the CLI's own group
  /// born mid-turn is work, with its command. A shebang hook that `/bin/sh -c` exec'd (`/bin/bash hook.sh`, review-mark P1), in the CLI's own group or a session of its own, and a
  /// login `-bash`, born after the turn's end, are the CLI's own. A hook shell (`sh`) born mid-turn is neither, as before: not work, and not waited for. Its `git` still holds.
  func testAShellIsReadByItsBirthNeverItsGroup() {
    let start: UInt64 = 1_000_000_000
    let turnStart = start + 500_000_000
    let turnEnd = start + 900_000_000
    let mid = turnStart + 100_000_000
    let after = turnEnd + 1_000_000
    let turns = AgentTurnWindows([Self.turn(from: turnStart, to: turnEnd)])
    let snapshot = [
      entry(100, parent: 1, at: start, "claude.exe", group: 100),
      entry(101, parent: 100, at: mid, "zsh", group: 100, arguments: ["/bin/zsh", "-c", "-l", "npm test"]),
      entry(102, parent: 101, at: mid + 1, "npm", group: 100),
      entry(103, parent: 100, at: after, "bash", group: 100, arguments: ["/bin/bash", "/private/tmp/owner/hooks/stop.sh"]),
      entry(104, parent: 103, at: after + 1, "npm", group: 100),
      entry(105, parent: 100, at: after, "bash", group: 105, arguments: ["/bin/bash", "/private/tmp/owner/hooks/notify.sh"]),
      entry(106, parent: 100, at: after, "bash", group: 100, arguments: ["-bash"]),
      entry(107, parent: 100, at: mid, "sh", group: 107),
      entry(108, parent: 107, at: mid + 1, "git", group: 107),
    ]

    XCTAssertEqual(ProtectedOperationScan.backgroundProcesses(in: snapshot, root: 100, turns: turns).map(\.pid), [101, 102])
    XCTAssertEqual(ProtectedOperationScan.helpersInFlight(in: snapshot, root: 100, turns: turns).map(\.pid), [103, 105, 106, 108])
    XCTAssertEqual(ProtectedOperationScan.ownGit(in: snapshot, root: 100, turns: turns).map(\.pid), [108])
  }

  /// ⟲ (e) A lazy server a turn started — a language server for a file the agent opened, an MCP server it first called — is the agent's work with what it runs, as on main: it holds
  /// below the mark, and the mark may stop it. One the CLI restarts between turns is its own: the rotation waits for it, and it never ends, so it holds until a click (CT-260).
  func testALazyServerIsReadByWhenItWasBorn() {
    let start: UInt64 = 1_000_000_000
    let turnStart = start + 500_000_000
    let turnEnd = start + 900_000_000
    let turns = AgentTurnWindows([Self.turn(from: turnStart, to: turnEnd)])
    let midTurn = [
      entry(100, parent: 1, at: start, "claude.exe", group: 100),
      entry(101, parent: 100, at: turnStart + 10_000_000, "node", group: 100),
      entry(102, parent: 101, at: turnStart + 11_000_000, "tsserver", group: 100),
    ]
    XCTAssertEqual(ProtectedOperationScan.backgroundProcesses(in: midTurn, root: 100, turns: turns).map(\.pid), [101, 102])
    XCTAssertEqual(ProtectedOperationScan.helpersInFlight(in: midTurn, root: 100, turns: turns), [])

    let restarted = [midTurn[0], entry(103, parent: 100, at: turnEnd + 300_000_000, "node", group: 100)]
    XCTAssertEqual(ProtectedOperationScan.backgroundProcesses(in: restarted, root: 100, turns: turns), [])
    XCTAssertEqual(ProtectedOperationScan.helpersInFlight(in: restarted, root: 100, turns: turns).map(\.pid), [103])
  }

  /// ⟲ review-mark P2, F3, F4, mutant "only the ones born since": the wait counts what the CLI started for itself whenever it was born. A server it restarted long before the rotation,
  /// a hook born a second before the run began, and git under either: all waited for, so retire never ends one that runs.
  func testTheWaitCountsWhatTheCLIStartedWheneverItWasBorn() {
    let start: UInt64 = 1_000_000_000
    let turns = AgentTurnWindows([Self.turn(from: start + 30_000_000, to: start + 35_000_000), Self.turn(from: start + 900_000_000, to: start + 999_000_000)])
    let snapshot = [
      entry(100, parent: 1, at: start, "claude.exe", group: 100),
      entry(101, parent: 100, at: start + 40_000_000, "node", group: 101),  // a server the CLI restarted while idle, long before
      entry(102, parent: 101, at: start + 41_000_000, "git", group: 101),  // a git it runs
      entry(103, parent: 100, at: start + 999_500_000, "node", group: 103),  // a hook, born at the last turn's end
    ]

    XCTAssertEqual(ProtectedOperationScan.helpersInFlight(in: snapshot, root: 100, turns: turns).map(\.pid), [101, 103, 102])
    XCTAssertEqual(ProtectedOperationScan.backgroundProcesses(in: snapshot, root: 100, turns: turns), [])
  }

  /// ⟲ lane-mark6 item 7, lane-mark8 item 2, mutant "every one of the CLI's own is in the Stop phase": before Corc types, only the hooks the CLI started at the end of the agent's last
  /// turn count, from its margin before that end on: a Stop hook, and a Notification hook a minute later, born with Corc's own Notification run. A server it restarted between earlier
  /// turns, one it started after the last turn with no hook of Corc's beside it, a job of the last turn and a startup child don't. With a turn running, or none ended yet, there is none.
  func testTheStopPhaseIsWhatTheCLIStartedAtTheLastTurnsEnd() {
    let start: UInt64 = 1_000_000_000
    let firstEnd = start + 300_000_000
    let lastStart = start + 500_000_000
    let lastEnd = start + 900_000_000
    let notification = AgentTurnWindows.HookStamp(at: Self.date(lastEnd + 60_000_000), event: .notification)
    let turns = AgentTurnWindows(
      [Self.turn(from: start + 100_000_000, to: firstEnd), Self.turn(from: lastStart, to: lastEnd)], stamps: [notification])
    let snapshot = [
      entry(100, parent: 1, at: start, "claude.exe", group: 100),
      entry(101, parent: 100, at: start + 2_000_000, "node", group: 100),  // a startup server
      entry(102, parent: 100, at: firstEnd + 60_000_000, "node", group: 102),  // a server restarted between turns
      entry(103, parent: 100, at: lastStart + 10_000_000, "zsh", group: 103),  // the last turn's job
      entry(104, parent: 100, at: lastEnd - 5_000, "node", group: 104),  // a Stop hook, born 5 ms before Corc's
      entry(105, parent: 104, at: lastEnd - 4_000, "claude.exe", group: 104),
      entry(106, parent: 100, at: lastEnd + 60_000_100, "terminal-notifier", group: 106),  // a Notification hook a minute later
      entry(107, parent: 100, at: lastEnd + 30_000_000, "node", group: 107),  // a server restarted after the last turn
    ]

    XCTAssertEqual(ProtectedOperationScan.stopPhase(in: snapshot, root: 100, turns: turns).map(\.pid), [104, 106])
    XCTAssertEqual(ProtectedOperationScan.helpersInFlight(in: snapshot, root: 100, turns: turns).map(\.pid), [102, 104, 106, 107], "the CLI's own, for the waits")
    XCTAssertEqual(
      ProtectedOperationScan.helpersInFlight(in: snapshot, root: 100, turns: turns).map(\.cliOwn), [.betweenTurns, .hook, .hook, .betweenTurns], "each by what it is")
    let running = AgentTurnWindows(turns.windows + [AgentTurnWindows.Window(start: Self.date(lastEnd + 120_000_000), end: nil)])
    XCTAssertEqual(ProtectedOperationScan.stopPhase(in: snapshot, root: 100, turns: running), [], "a turn runs")
    XCTAssertEqual(ProtectedOperationScan.stopPhase(in: snapshot, root: 100, turns: .none), [], "no turn ended yet")
  }

  /// ⟲ What no wait would see end is never waited for: Corc's own helper (`commandos-agent`, also its MCP server), a startup child, one from launch and the CLI's sleep inhibitor. A hook
  /// under `sh` and the CLI's own git, born between turns, are waited for; neither holds. Only the CLI's direct children count, one per tree.
  func testTheWaitLeavesOutWhatLivesAsLongAsTheCLI() {
    let start: UInt64 = 1_000_000_000
    let late = start + 600_000_000
    let snapshot = [
      entry(100, parent: 1, at: start, "claude.exe", group: 100),
      entry(101, parent: 100, at: start + 2_000_000, "node", group: 100),  // an MCP server at startup
      entry(102, parent: 100, at: start + 23_000_000, "npm", group: 100),  // an MCP server from launch, past the grace
      entry(103, parent: 100, at: late, "commandos-agent", group: 100),
      entry(104, parent: 100, at: late, "caffeinate", in: Self.system, group: 100, arguments: Self.inhibitor),
      entry(105, parent: 100, at: late, "sh", group: 105),  // a hook under sh
      entry(106, parent: 105, at: late + 1, "python3", group: 105),
      entry(107, parent: 100, at: late + 2, "git", group: 100),  // the CLI's own git
    ]
    let launchTime = LaunchTimeProcesses().noting(Array(snapshot.prefix(3)), root: 100, hasTurnActivity: false)

    XCTAssertEqual(ProtectedOperationScan.backgroundProcesses(in: snapshot, root: 100, turns: Self.beforeAnyTurn), [])
    XCTAssertEqual(
      ProtectedOperationScan.helpersInFlight(in: snapshot, root: 100, turns: Self.beforeAnyTurn, launchTime: launchTime).map(\.pid), [105, 107])
    XCTAssertEqual(
      ProtectedOperationScan.helpersInFlight(in: snapshot, root: 100, turns: Self.beforeAnyTurn).map(\.pid), [102, 105, 107], "with no launch-time set")
  }

  /// ⟲ lane-mark3 item 8, mutant "the CLI's git is a helper like any other": Corc never stops git. A `git` in the CLI's own trees — its own, one a hook runs, or one a startup MCP
  /// server runs — is listed for the tick (`ownGit`), so the safe point waits and the banner names it, and the run's wait sees it wherever it runs. Corc's own helper's tree stays
  /// out, as before. The agent's own git holds among its work.
  func testTheCLIsOwnGitHoldsAsGitAlwaysDid() {
    let start: UInt64 = 1_000_000_000
    let late = start + 600_000_000
    let turns = AgentTurnWindows([Self.turn(from: start + 700_000_000, to: start + 800_000_000)])
    let mid = start + 710_000_000
    let snapshot = [
      entry(100, parent: 1, at: start, "claude.exe", group: 100),
      entry(101, parent: 100, at: start + 2_000_000, "node", group: 100),  // an MCP server at startup
      entry(102, parent: 101, at: late, "git", group: 100),  // a git it runs
      entry(103, parent: 100, at: late, "git", group: 103),  // the CLI's own git, between turns
      entry(104, parent: 100, at: late, "node", group: 104),  // a hook, between turns
      entry(105, parent: 104, at: late + 1, "git-remote-https", group: 104),
      entry(106, parent: 100, at: late, "commandos-agent", group: 100),
      entry(107, parent: 106, at: late + 1, "git", group: 100),  // under Corc's own helper
      entry(108, parent: 100, at: mid, "zsh", group: 108),  // a Bash-tool command
      entry(109, parent: 108, at: mid + 1, "git", group: 108),
    ]

    XCTAssertEqual(ProtectedOperationScan.ownGit(in: snapshot, root: 100, turns: turns).map(\.pid), [102, 103, 105])
    XCTAssertEqual(ProtectedOperationScan.backgroundProcesses(in: snapshot, root: 100, turns: turns).map(\.pid), [108, 109])
    XCTAssertEqual(ProtectedOperationScan.helpersInFlight(in: snapshot, root: 100, turns: turns).map(\.pid), [103, 104, 102, 105])
  }

  /// review-mark P3, a known gap that predates this rule: a `git` under a startup MCP server that is also in the launch-time set is in no list, so retire would end it.
  func testGitUnderAStartupServerFromLaunchIsAKnownGap() {
    let start: UInt64 = 1_000_000_000
    let root = entry(100, parent: 1, at: start, "claude.exe", group: 100)
    let server = entry(101, parent: 100, at: start + 2_000_000, "node", group: 100)
    let launch = LaunchTimeProcesses().noting([root, server], root: 100, hasTurnActivity: false)
    let snapshot = [root, server, entry(102, parent: 101, at: start + 900_000_000, "git", group: 100)]
    let turns = Self.openTurn(since: start + 10_000_000)
    let held = ProtectedOperationScan.backgroundProcesses(in: snapshot, root: 100, turns: turns, launchTime: launch)
    let own = ProtectedOperationScan.ownGit(in: snapshot, root: 100, turns: turns, launchTime: launch)

    XCTExpectFailure("review-mark P3: git under a startup server from launch is in no list (a known gap, not fixed in lane-mark6)")
    XCTAssertFalse(held.isEmpty && own.isEmpty, "git under a startup, launch-time server is in no list")
  }

  /// ⟲ Codex by the same rule: a command it runs mid-turn is work, and `git` it runs for itself after a turn's end is its own, waited for and never held. The code-mode host lives as long
  /// as the pane: born mid-turn or not, it is the CLI's own by its name and folder, as before, never waited for, and what it starts holds.
  func testCodexIsReadByWhenEachWasBorn() {
    let start: UInt64 = 1_000_000_000
    let bin = "/opt/homebrew/Caskroom/codex/0.166.0/bin"
    let turns = AgentTurnWindows([Self.turn(from: start + 70_000_000, to: start + 92_000_000)])
    let snapshot = [
      entry(200, parent: 1, at: start, "codex", in: bin, group: 200),
      entry(201, parent: 200, at: start + 1_090_000, "commandos-agent", group: 200),
      entry(202, parent: 200, at: start + 75_100_000, "codex-code-mode-host", in: bin, group: 202),
      entry(203, parent: 202, at: start + 80_000_000, "node", group: 202),
      entry(204, parent: 200, at: start + 72_000_000, "sleep", group: 204),  // a command the agent runs
      entry(205, parent: 200, at: start + 95_000_000, "git", group: 200),
    ]

    XCTAssertEqual(ProtectedOperationScan.backgroundProcesses(in: snapshot, root: 200, turns: turns).map(\.pid), [203, 204])
    XCTAssertEqual(ProtectedOperationScan.helpersInFlight(in: snapshot, root: 200, turns: turns).map(\.pid), [205])
    XCTAssertEqual(ProtectedOperationScan.helpersInFlight(in: snapshot, root: 200, turns: Self.beforeAnyTurn).map(\.pid), [204, 205], "the host is never waited for")
  }

  /// ⟲ The live read of a real tree, with the real `/usr/bin/caffeinate`: a fake CLI starts one for itself (a
  /// direct child in its own group), one under a shell that leads a session of its own (as Claude's Bash tool
  /// starts a command), and one that such a shell `exec`ed. Only the first is the CLI's own.
  func testTheLiveSnapshotTellsTheCLIsOwnCaffeinateFromOneTheAgentRan() throws {
    let ready = scratch.appendingPathComponent("ready").path
    let script = """
      use POSIX qw(setsid);
      select(undef, undef, undef, 0.3);
      my $own = fork(); if ($own == 0) { exec('/usr/bin/caffeinate', '-i', '-t', '20'); }
      my $shell = fork(); if ($shell == 0) { setsid(); exec('/bin/bash', '-c', '/usr/bin/caffeinate -i -t 20; true'); }
      my $execed = fork(); if ($execed == 0) { setsid(); exec('/usr/bin/caffeinate', '-i', '-t', '20'); }
      open(my $r, '>', '\(ready)'); print $r "$own $shell $execed"; close $r;
      sleep 25;
      """
    let cli = Process()
    cli.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
    cli.arguments = ["-e", script]
    try cli.run()
    defer {
      let tree = ProtectedOperationScan.snapshot(root: cli.processIdentifier)
      for process in tree.reversed() { kill(process.pid, SIGKILL) }
      cli.waitUntilExit()
    }
    func written() -> [Int32] {
      ((try? String(contentsOfFile: ready, encoding: .utf8)) ?? "").split(separator: " ").compactMap { Int32($0) }
    }
    XCTAssertTrue(FakeCLIPanes.waitUntil { written().count == 3 })
    let pids = written()
    // Each child reads as `perl` until its exec lands: wait (bounded) for the three caffeinates.
    var snapshot: [ProcessSnapshotEntry] = []
    let isExeced = FakeCLIPanes.waitUntil {
      snapshot = ProtectedOperationScan.snapshot(root: cli.processIdentifier)
      return snapshot.filter { $0.name == "caffeinate" }.count == 3 && snapshot.count == 5
    }
    XCTAssertTrue(isExeced, "\(snapshot)")

    let found = ProtectedOperationScan.backgroundProcesses(in: snapshot, root: cli.processIdentifier, turns: Self.inATurn, startupGrace: 0)

    let own = try XCTUnwrap(snapshot.first { $0.pid == pids.first }, "\(snapshot)")
    XCTAssertEqual(own.arguments, ["/usr/bin/caffeinate", "-i", "-t", "20"])
    XCTAssertEqual(own.folder, ProtectedOperationScan.sleepInhibitorFolder, "the real path of the system's caffeinate")
    XCTAssertEqual(own.processGroup, snapshot.first?.processGroup, "the CLI's own child left its group")
    XCTAssertFalse(found.map(\.pid).contains(own.pid), "the CLI's own caffeinate holds: \(found)")
    XCTAssertEqual(
      ProtectedOperationScan.helpersInFlight(in: snapshot, root: cli.processIdentifier, turns: Self.inATurn, startupGrace: 0), [],
      "a rotation would wait for the CLI's own caffeinate")
    XCTAssertEqual(found.map(\.name).sorted(), ["bash", "caffeinate", "caffeinate"], "\(found)")
    XCTAssertTrue(found.map(\.pid).contains(pids.last ?? 0), "an exec'ed caffeinate passed: \(found)")
    XCTAssertEqual(snapshot.first { $0.pid == pids.last }?.processGroup, pids.last, "the exec'ed one leads its own group")
  }

  /// ⟲ lane-mark16 item 6 (review-mark6 MI), mutant "the scan reads no git arguments": git's background helpers are told by their arguments (Chase's ruling of 2026-11-06), so
  /// the scan reads them for every process named `git`, wherever it runs in the tree, and for no other process (but the CLI's own sleep inhibitor). A live tree: the CLI's
  /// `git cat-file --batch` (fed by a pipe the CLI holds) and a `sleep` under a hook shell.
  func testTheScanReadsTheArgumentsOfEveryGit() throws {
    let ready = scratch.appendingPathComponent("ready").path
    let script = """
      use POSIX qw(setsid);
      pipe(my $r, my $w);
      my $git = fork(); if ($git == 0) { close $w; open(STDIN, '<&', $r); exec('/usr/bin/git', 'cat-file', '--batch'); }
      close $r;
      my $hook = fork(); if ($hook == 0) { setsid(); exec('/bin/sh', '-c', '/bin/sleep 20; true'); }
      open(my $f, '>', '\(ready)'); print $f "$git $hook"; close $f;
      sleep 25;
      """
    let cli = Process()
    cli.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
    cli.arguments = ["-e", script]
    try cli.run()
    defer {
      let tree = ProtectedOperationScan.snapshot(root: cli.processIdentifier)
      for process in tree.reversed() { kill(process.pid, SIGKILL) }
      cli.waitUntilExit()
    }
    var snapshot: [ProcessSnapshotEntry] = []
    let isExeced = FakeCLIPanes.waitUntil {
      snapshot = ProtectedOperationScan.snapshot(root: cli.processIdentifier)
      return snapshot.contains { $0.name == "git" } && snapshot.contains { $0.name == "sleep" }
    }
    XCTAssertTrue(isExeced, "\(snapshot)")

    let git = try XCTUnwrap(snapshot.first { $0.name == "git" }, "\(snapshot)")
    let sleep = try XCTUnwrap(snapshot.first { $0.name == "sleep" }, "\(snapshot)")
    XCTAssertEqual(git.arguments.map { Array($0.dropFirst()) }, ["cat-file", "--batch"], "MI: the scan read no arguments for git: \(git)")
    XCTAssertNil(sleep.arguments, "the scan read arguments for a process that is no git: \(sleep)")
  }

  func testAQuietCLIHasNoBackgroundProcess() {
    let snapshot = [entry(100, parent: 1, at: 10, "claude"), entry(101, parent: 100, at: 11, "node")]

    XCTAssertEqual(ProtectedOperationScan.backgroundProcesses(in: snapshot, root: 100, turns: Self.openTurn(since: 20)), [])
    XCTAssertEqual(ProtectedOperationScan.helpersInFlight(in: snapshot, root: 100, turns: .none), [])
  }

  /// ⟲ (a) and (b) on a live tree, as Claude 2.1.318 starts them (headed-mark): a fake CLI starts a child at once (a startup server), then a job that leads a session of its own, as
  /// the Bash tool's shell does, inside its turn. After the turn's end it starts three hooks: one that leads a session of its own, one in the CLI's own group as older Claude ran them,
  /// and a shebang-bash script that `/bin/sh -c` ran (review-mark P1 live: it reads as `/bin/bash hook.sh`). The job alone is a background process; the rotation waits for each hook.
  /// The fake's turn is short, so a hook's reach is the second after the end only. The job, 0.4 s before the end, is the agent's: a turn is its own to its end (lane-mark9 item 1).
  func testTheLiveTreeIsToldByTheTurns() throws {
    let ready = scratch.appendingPathComponent("ready").path
    let hook = scratch.appendingPathComponent("hook.sh")
    try "#!/bin/bash\n/bin/sleep 20\ntrue\n".write(to: hook, atomically: true, encoding: .utf8)
    XCTAssertEqual(chmod(hook.path, 0o755), 0)
    let script = """
      use POSIX qw(setsid);
      use Time::HiRes qw(time sleep);
      my $early = fork(); if ($early == 0) { exec('/bin/sleep', '30'); }
      sleep 0.8;
      my $job = fork(); if ($job == 0) { setsid(); exec('/bin/sleep', '31'); }
      sleep 0.4;
      my $end = sprintf('%.6f', time);
      sleep 0.3;
      my $sid = fork(); if ($sid == 0) { setsid(); exec('/bin/sleep', '32'); }
      my $own = fork(); if ($own == 0) { exec('/bin/sleep', '33'); }
      my $sh = fork(); if ($sh == 0) { setsid(); exec('/bin/sh', '-c', '\(hook.path)'); }
      open(my $r, '>', '\(ready)'); print $r "$job $sid $own $sh $end"; close $r;
      sleep 30;
      """
    let cli = Process()
    cli.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
    cli.arguments = ["-e", script]
    try cli.run()
    defer {
      let tree = ProtectedOperationScan.snapshot(root: cli.processIdentifier)
      for process in tree.reversed() { kill(process.pid, SIGKILL) }
      cli.waitUntilExit()
    }
    func written() -> [String] {
      ((try? String(contentsOfFile: ready, encoding: .utf8)) ?? "").split(separator: " ").map(String.init)
    }
    XCTAssertTrue(FakeCLIPanes.waitUntil { written().count == 5 })
    let fields = written()
    let pids = fields.prefix(4).compactMap { Int32($0) }
    let end = try XCTUnwrap(Double(fields.last ?? ""), "\(fields)")
    // Each child reads as `perl` until its exec lands, and the script's bash starts its sleep a moment later.
    var snapshot: [ProcessSnapshotEntry] = []
    let isRunning = FakeCLIPanes.waitUntil {
      snapshot = ProtectedOperationScan.snapshot(root: cli.processIdentifier)
      return snapshot.filter { $0.name == "sleep" }.count == 5 && snapshot.contains { $0.name == "bash" }
    }
    XCTAssertTrue(isRunning, "\(snapshot)")
    let rootEntry = try XCTUnwrap(snapshot.first, "\(snapshot)")
    // Its first prompt half a second in: the startup server came before it (lane-mark11 item 1), the job after it.
    let turns = AgentTurnWindows([AgentTurnWindows.Window(start: Self.date(rootEntry.startMicroseconds + 500_000), end: Date(timeIntervalSince1970: end))])

    // The fake's turn is shorter than the App's second of reach before a hook stamp: none before the end here, 1 s after it.
    let reach = AgentTurnWindows.HookReach(before: 0, after: 1)
    let found = ProtectedOperationScan.backgroundProcesses(
      in: snapshot, root: cli.processIdentifier, turns: turns, startupGrace: 0.5, hookReach: reach)
    let waited = ProtectedOperationScan.helpersInFlight(
      in: snapshot, root: cli.processIdentifier, turns: turns, startupGrace: 0.5, hookReach: reach)

    XCTAssertEqual(pids.count, 4, "\(fields)")
    XCTAssertEqual(found.compactMap(\.pid), [pids[0]], "\(found)")
    XCTAssertEqual(Set(waited.compactMap(\.pid)), Set(pids.dropFirst()), "\(waited)")
    XCTAssertEqual(Set(waited.map(\.cliOwn)), [.hook], "each born with the turn's end: \(waited)")
    XCTAssertEqual(snapshot.first { $0.pid == pids[0] }?.processGroup, pids[0], "the job leads a group of its own")
    XCTAssertEqual(snapshot.first { $0.pid == pids[1] }?.processGroup, pids[1], "the 2.1.318 hook leads a group of its own")
    XCTAssertEqual(snapshot.first { $0.pid == pids[2] }?.processGroup, rootEntry.processGroup, "the older hook left the CLI's group")
    XCTAssertEqual(snapshot.first { $0.pid == pids[3] }?.name, "bash", "the script hook no longer runs as bash: \(snapshot)")
  }

  // MARK: The git index lock

  /// ⟲ A22: the real index lock, found through `git rev-parse --absolute-git-dir` — for the main
  /// folder, and for an Own copy, whose index lives under the main repository's `.git/worktrees/`.
  func testTheIndexLockIsFoundForTheMainFolderAndAnOwnCopy() throws {
    let main = scratch.appendingPathComponent("repo", isDirectory: true)
    let copy = scratch.appendingPathComponent("own-copy", isDirectory: true)
    try FileManager.default.createDirectory(at: main, withIntermediateDirectories: true)
    try git(["init", "-q", "-b", "main"], in: main)
    try "x\n".write(to: main.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
    try git(["add", "a.txt"], in: main)
    try git(["-c", "user.name=t", "-c", "user.email=t@example.invalid", "commit", "-q", "-m", "one"], in: main)
    try git(["worktree", "add", "-q", copy.path, "-b", "own"], in: main)

    let mainDir = try XCTUnwrap(ProtectedOperationScan.gitDirectory(of: main.path))
    let copyDir = try XCTUnwrap(ProtectedOperationScan.gitDirectory(of: copy.path))
    XCTAssertEqual(mainDir.resolvingSymlinksInPath().path, main.appendingPathComponent(".git").resolvingSymlinksInPath().path)
    XCTAssertTrue(copyDir.path.contains("/.git/worktrees/"), copyDir.path)

    XCTAssertNil(ProtectedOperationScan.indexLock(in: mainDir))
    FileManager.default.createFile(atPath: copyDir.appendingPathComponent("index.lock").path, contents: Data())
    XCTAssertNil(ProtectedOperationScan.indexLock(in: mainDir), "the Own copy's lock is not the main folder's")
    XCTAssertEqual(ProtectedOperationScan.indexLock(in: copyDir)?.kind, .gitIndexLock)
    FileManager.default.createFile(atPath: mainDir.appendingPathComponent("index.lock").path, contents: Data())
    XCTAssertEqual(ProtectedOperationScan.indexLock(in: mainDir)?.kind, .gitIndexLock)
  }

  /// Git adds one line break to the path it prints. The folder's own, at the end of its name, must stay.
  func testAGitDirectoryWhoseNameEndsInALineBreakIsFound() throws {
    let bare = scratch.appendingPathComponent("bare\n", isDirectory: true)
    try FileManager.default.createDirectory(at: bare, withIntermediateDirectories: true)
    try git(["init", "-q", "--bare"], in: bare)
    XCTAssertEqual(ProtectedOperationScan.gitDirectory(of: bare.path)?.lastPathComponent, "bare\n")
  }

  func testAFolderOutsideARepositoryHasNoGitDirectory() {
    XCTAssertNil(ProtectedOperationScan.gitDirectory(of: scratch.path))
  }

  // MARK: Helpers

  private func entry(
    _ pid: Int32, parent: Int32, at start: UInt64, _ name: String, in folder: String? = nil, group: Int32? = nil,
    arguments: [String]? = nil
  ) -> ProcessSnapshotEntry {
    ProcessSnapshotEntry(
      pid: pid, parent: parent, startMicroseconds: start, name: name, folder: folder, processGroup: group,
      arguments: arguments)
  }

  private func git(_ arguments: [String], in folder: URL) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments = arguments
    process.currentDirectoryURL = folder
    // Never an ambient GIT_DIR or GIT_WORK_TREE (the git hooks of a checkout set them).
    process.environment = ["PATH": "/usr/bin:/bin", "HOME": scratch.path]
    try process.run()
    process.waitUntilExit()
    XCTAssertEqual(process.terminationStatus, 0, "git \(arguments.joined(separator: " "))")
  }
}
