import struct AgentSignalsCore.AgentTurnWindows
import CommandOSShell
import Darwin
import Foundation
import SessionRotation
import enum SessionAllocation.Provider

/// One process under an agent's CLI, as the protected-operation scan reads it.
public struct ProcessSnapshotEntry: Sendable, Equatable, Codable {
  public let pid: Int32
  public let parent: Int32
  public let startMicroseconds: UInt64
  /// The executable's file name (`proc_pidpath`'s last part).
  public let name: String
  /// The executable's folder (`proc_pidpath` without its last part); nil when it couldn't be read.
  public let folder: String?
  /// Its process group (`pbi_pgid`); nil when it wasn't read.
  public let processGroup: Int32?
  /// The arguments it was started with, the program's name first. Read only for a process the scan tells by
  /// them (`ProtectedOperationScan.isOwnSleepInhibitor`, and `git` for its helpers: `isGitHelper`); nil for any other, or when they couldn't be read.
  public let arguments: [String]?

  /// One of git's background helpers, the fsmonitor or credential-cache daemon (`GitBackgroundHelper`, lane-mark15 item 1): no git work and none of the agent's. No look lists
  /// it, holds on it or names it, and it ends with the old CLI.
  public var isGitHelper: Bool {
    GitBackgroundHelper.isHelper(name: name, arguments: arguments)
  }

  public init(
    pid: Int32, parent: Int32, startMicroseconds: UInt64, name: String, folder: String? = nil,
    processGroup: Int32? = nil, arguments: [String]? = nil
  ) {
    self.pid = pid
    self.parent = parent
    self.startMicroseconds = startMicroseconds
    self.name = name
    self.folder = folder
    self.processGroup = processGroup
    self.arguments = arguments
  }
}

/// What holds a rotation back (core-three I4, A22, F3 #2): the agent's work under the CLI, or the git index lock of the agent's folder. Rotate Anyway names the processes it will stop
/// (PF13); the lock is only ever waited for. What the CLI starts for itself is its own: a rotation waits for it, and never names it as the agent's work or stops it on its own
/// (`helpersInFlight`). Each direct child of the CLI is told by what it is and when it was born (lane-mark6 item 1, lane-mark8 item 2: `directChild`, `AgentTurnWindows.place`),
/// never by its process group: Claude 2.1.318 starts every hook as the leader of a session of its own, as it starts the Bash tool's shell (headed-mark, 2026-11-05).
public enum ProtectedOperationScan {
  /// The helper Corc runs for every hook, the status line and the `commandos` MCP server.
  public static let helperName = "commandos-agent"
  /// A direct child the CLI started this soon after its own start is one of its long-lived ones: an MCP server, the startup `git` calls (A22), unless it was born inside one of the
  /// agent's tool calls or at an agent's end (`isStartupChild`, lane-mark13 item 8a).
  public static let startupGrace: TimeInterval = 15
  /// Claude runs its hooks and its status line through `/bin/sh -c` (A22 "hook runs"); the Bash tool's commands run in the user's own shell. A direct `sh` child born inside a turn,
  /// with what it runs, is never the agent's work (review-f3 P4: the status-line chain sh → helper exec → the user's command). One born at any other time is the CLI's own, as any is.
  public static let hookShellName = "sh"
  /// Codex starts this at its first `exec` tool call, as a direct child of its own process, and keeps it
  /// until the pane ends: one of the CLI's own long-lived children, seen live on 0.157.1 (C0b delta 6) and
  /// 0.161.0 (C0b2 R9). It ships beside `codex` (`<Caskroom>/codex/<version>/bin/`).
  public static let codexCodeModeHostName = "codex-code-mode-host"
  static let codexName = "codex"
  /// Claude keeps the Mac awake while it works: when a turn starts it runs `caffeinate -i -t 300` for itself,
  /// kills it 30 s after the turn ends, and replaces it every 4 minutes while it holds one (2.1.296's own
  /// code and its live trees, lane-proc B; no setting turns it off). It is the CLI's own helper, never the
  /// session's work. Held as work, it sent every rotation back: the handoff turn itself starts one, by a pid
  /// no banner could have named (headed QA 2026-10-11).
  public static let sleepInhibitorName = "caffeinate"
  /// Where the system's own `caffeinate` is. Another executable of that name — one in a project's
  /// `node_modules/.bin`, say — is not the CLI's sleep helper (review-proc LOW-1).
  public static let sleepInhibitorFolder = "/usr/bin"
  /// On Claude, how far before the last turn's end a hook may be born and still be of the Stop phase (`stopPhase`): Claude starts its Stop hooks side by side once the turn's reply is
  /// done, Corc's own among them. headed-mark measured 13 turns of 2.1.318: every Stop hook was born from 20 ms before Corc's Stop helper to 1 ms after it. 2 s is 100 times that.
  /// It no longer places a birth (lane-mark9 item 1): a turn is the agent's to its very end, and the end's own hooks are told by its stamp (`AgentTurnWindows.place`).
  public static let claudeTurnEndLag: TimeInterval = 2
  /// The same on Codex: 1 s (lane-mark8 item 2 step 6, review-mark round 2 R3). Codex writes `task_complete` to its rollout before it runs `notify`, so its `notify` is born after
  /// that end, and the 2 s after it are its hook's (`AgentTurnWindows.codexHookReach`). The margin covers only the rollout's own clock against the kernel's.
  public static let codexTurnEndLag: TimeInterval = 1

  /// The margin for the turns of `provider`'s CLI, for the Stop phase. Turns with no CLI named get the widest: more waits before Corc types.
  public static func turnEndLag(for provider: Provider?) -> TimeInterval {
    switch provider {
    case .claude?: claudeTurnEndLag
    case .codex?: codexTurnEndLag
    case nil: max(claudeTurnEndLag, codexTurnEndLag)
    }
  }

  /// What one direct child of the CLI is, by the rules below, in order (lane-mark8 item 2). `git` anywhere is read apart from these (`ownGit`, `ProtectedOperation.isGit`): it always
  /// holds, never ends, and Rotate Anyway never passes it.
  enum DirectChild: Equatable {
    /// Corc's own helper, or a child the CLI started as it started (`startupGrace`): never seen, with what runs under it.
    case unseen
    /// One the CLI keeps for as long as it runs: a member of the launch-time set in any process group (`LaunchTimeProcesses`; lane-mark8 item 2 step 3, review-mark round 2 R2),
    /// Codex's code-mode host, Claude's sleep inhibitor (`isOwnSleepInhibitor`). Only that one process is left out: what it starts is walked as the agent's work, so an MCP tool's
    /// build or browser holds, and its banner names it (lane-mark4 item 3). No rotation waits for it, and it ends with the CLI at retire.
    case longLived(isFromLaunch: Bool)
    /// The agent's work, with everything under it: born inside one of the CLI's tool calls (step 4), inside one of the agent's turns to its end (step 6, lane-mark9 item 1), or
    /// where Corc has no record (step 8, as on main).
    case work
    /// A hook shell (`sh`) the rules above would call work: never the agent's work, as before. A `git` under it still holds (`ownGit`).
    case hookShell
    /// The CLI's own, with everything under it: a hook (step 5), or what it started between the agent's turns (step 7). The mark never stops it.
    case cliOwn(CLIOwnKind)
  }

  /// What `child`, a direct child of `root`, is (`DirectChild`), in order: Corc's helper or a startup child; a launch-time member, the code-mode host or the sleep inhibitor; then by
  /// where the records place its birth (`AgentTurnWindows.place`), or placed it once for good (`verdicts`, lane-mark8 item 3).
  ///
  /// A startup child is one the CLI started in its first `startupGrace` that the records place in no tool call and at no agent's end (`isStartupChild`, lane-mark13 item 8a). A
  /// fresh session gets its kickoff as its first prompt at once, and Continue a few seconds after the switch: what its agent starts in those first 15 s, like a dev server it restarts
  /// in the Continue turn, is its work (review-mark3 R4-1), and the owner's Stop hook at the kickoff turn's end is a hook of the Stop phase (lane-mark10 item 2, headed-mark2 M1b and
  /// M7): each is placed by the windows as any other. Everything else in those 15 s is the CLI's start, as on main: its MCP and plugin servers, its `SessionStart` hooks, a hook
  /// of its first prompt. lane-mark11 item 1 ended the startup at the first turn activity, and lane-mark12 item 11 a stamp's reach before it; but a fresh session's MCP launcher is
  /// born ~0.16 s before its kickoff prompt's helper (headed-mark4: −0.159, −0.182, −0.152 s), so it was that prompt's hook, and held every rotated session until Rotate Anyway.
  /// Claude runs `UserPromptSubmit` hooks in line, so a first prompt's hook has ended before its turn can reach a safe point (headed-mark4 Q8). Codex starts its MCP servers as its
  /// first turn starts (codex-0161-probe2 G2a): in no call and at no turn's end, they are startup children too.
  static func directChild(
    _ child: ProcessSnapshotEntry, of root: ProcessSnapshotEntry, turns: AgentTurnWindows, startupGrace: TimeInterval, launchTime: LaunchTimeProcesses,
    hookReach: AgentTurnWindows.HookReach? = nil, verdicts: ChildVerdicts = ChildVerdicts()
  ) -> DirectChild {
    let reach = hookReach ?? AgentTurnWindows.hookReach(for: turns.provider)
    if child.name == helperName || child.isGitHelper { return .unseen }
    // A verdict fixed at its first settled look stands as the turns age (lane-mark8 item 3), the startup decision with it (lane-mark14 item 1): a settled child is never read for
    // its startup again. Until then, the windows decide now.
    let settled = verdicts.verdict(of: child, under: root)
    if settled == .startupChild { return .unseen }
    if settled == nil, isStartupChild(child, of: root, grace: startupGrace, turns: turns, reach: reach) { return .unseen }
    if launchTime.contains(child, of: root) { return .longLived(isFromLaunch: true) }
    if isCodeModeHost(child, of: root) || isOwnSleepInhibitor(child, of: root) { return .longLived(isFromLaunch: false) }
    var placement = turns.place(birth(of: child), reach: reach)
    if case .placed(let fixed)? = settled { placement = fixed }
    switch placement {
    case .hook: return .cliOwn(.hook)
    case .betweenTurns: return .cliOwn(.betweenTurns)
    case .toolCall, .turn, .unrecorded: return child.name == hookShellName ? .hookShell : .work
    }
  }

  /// The background processes in `snapshot` (every process under `root`, the root included): the agent's work, what retire would end that the owner may be told of. Each direct
  /// child of the root is read by `directChild`: one born inside one of the agent's turns (`turns`) is walked with everything under it; Corc's helper and everything under it is left
  /// out wherever it runs, and so is each launch-time helper itself under a server from launch. Left out with everything under them: each startup child (a blind spot that predates
  /// headed-89: what a startup MCP server starts later is never seen), a hook shell born in a turn, and what the CLI started for itself (`helpersInFlight`).
  public static func backgroundProcesses(
    in snapshot: [ProcessSnapshotEntry], root: Int32, turns: AgentTurnWindows, startupGrace: TimeInterval = startupGrace,
    launchTime: LaunchTimeProcesses = LaunchTimeProcesses(),
    hookReach: AgentTurnWindows.HookReach? = nil, verdicts: ChildVerdicts = ChildVerdicts()
  ) -> [ProtectedOperation] {
    guard let rootEntry = snapshot.first(where: { $0.pid == root }) else { return [] }
    let children = Dictionary(grouping: snapshot.filter { $0.pid != root }, by: \.parent)
    var found: [ProtectedOperation] = []
    /// `isFromLaunch`: the direct child this entry sits under is a server from launch.
    func walk(_ entry: ProcessSnapshotEntry, isFromLaunch: Bool) {
      guard entry.name != helperName, !entry.isGitHelper else { return }
      if !(isFromLaunch && launchTime.contains(entry, of: rootEntry)) { found.append(operation(entry)) }
      for child in children[entry.pid] ?? [] { walk(child, isFromLaunch: isFromLaunch) }
    }
    for child in children[root] ?? [] {
      switch directChild(child, of: rootEntry, turns: turns, startupGrace: startupGrace, launchTime: launchTime, hookReach: hookReach, verdicts: verdicts) {
      // A still-open tool call's own foreground work, with what runs under it, is no background process while that call runs (lane-mark12 item 6): an `npm test` seen twice 2 s
      // apart raised the process banner, with Rotate Anyway, and the floating ask, during the agent's work. Once the call ends, what still runs is one.
      case .work where turns.isInsideARunningToolCall(birth(of: child)): continue
      case .work: walk(child, isFromLaunch: false)
      case .longLived(let isFromLaunch): for below in children[child.pid] ?? [] { walk(below, isFromLaunch: isFromLaunch) }
      case .unseen, .hookShell, .cliOwn: continue
      }
    }
    return found
  }

  /// What the CLI started for itself that runs now, one per tree: each direct child of `root` that `directChild` reads as the CLI's own, named by what it is (`cliOwn`): a hook, as
  /// a Stop hook, a Notification hook or Codex's `notify` is, or what it started between turns, as a server it restarted while idle is (headed-89 U6, lane-mark6 item 1, lane-mark8
  /// item 2). A rotation waits for each to end, whenever it was born, and never names one as the agent's work or stops one on its own. Left out are the ones that live as long as the
  /// CLI, which no wait would see end: Corc's helper, each startup child and each long-lived one. Then every `git` in the CLI's own trees (`ownGit`): the run never goes on past one.
  public static func helpersInFlight(
    in snapshot: [ProcessSnapshotEntry], root: Int32, turns: AgentTurnWindows, startupGrace: TimeInterval = startupGrace,
    launchTime: LaunchTimeProcesses = LaunchTimeProcesses(),
    hookReach: AgentTurnWindows.HookReach? = nil, verdicts: ChildVerdicts = ChildVerdicts()
  ) -> [ProtectedOperation] {
    guard let rootEntry = snapshot.first(where: { $0.pid == root }) else { return [] }
    let tops = snapshot.compactMap { entry -> ProtectedOperation? in
      guard entry.pid != root, entry.parent == root,
        case .cliOwn(let kind) = directChild(entry, of: rootEntry, turns: turns, startupGrace: startupGrace, launchTime: launchTime, hookReach: hookReach, verdicts: verdicts)
      else { return nil }
      return operation(entry, cliOwn: kind)
    }
    let git = ownGit(in: snapshot, root: root, turns: turns, startupGrace: startupGrace, launchTime: launchTime, hookReach: hookReach, verdicts: verdicts)
    return tops + git.filter { !tops.contains($0) }
  }

  /// What an orphan is (lane-mark10 item 6, lane-mark11 item 2): a recorded descendant of the CLI that left its tree, its parent gone, keeps the class of the tree it came from, its
  /// `origin`, the CLI's direct child it came under, placed as `directChild` places one, by the name it had when the orphan was recorded under it (`TrackedProcessTree.Orphan.
  /// originName`, lane-mark12 item 13): an orphan of a hook shell (`sh`) born in a turn is the CLI's own, as the shell was. With no name, the orphan was read as the agent's work:
  /// held, named, and stoppable from a begin list at the mark.
  enum OrphanClass: Equatable {
    /// From one of the CLI's own trees (a hook, a hook shell, what it started between turns), or from a tree no record keeps (no origin): retire never ends it, and no rotation
    /// waits for it, holds on it or names it (lane-mark12 item 2, `sparedOrphans`). It outlives the rotation either way, as Claude itself never waits for one.
    case cliOwn
    /// From the agent's work, or what a long-lived helper started: the work rules. Listed, held below the mark and named, and stopped only from a begin list at the mark.
    case work
    /// From a startup child or Corc's helper, as in the tree: in no list, and retire ends it.
    case leftOut
  }

  /// `orphan`'s class, by its origin.
  static func orphanClass(
    _ orphan: TrackedProcessTree.Orphan, root: ProcessSnapshotEntry, turns: AgentTurnWindows, startupGrace: TimeInterval = startupGrace,
    launchTime: LaunchTimeProcesses = LaunchTimeProcesses(), hookReach: AgentTurnWindows.HookReach? = nil, verdicts: ChildVerdicts = ChildVerdicts()
  ) -> OrphanClass {
    guard let origin = orphan.origin else { return .cliOwn }
    let entry = ProcessSnapshotEntry(
      pid: origin.pid, parent: root.pid, startMicroseconds: origin.startMicroseconds, name: orphan.originName ?? "", processGroup: origin.processGroupID)
    switch directChild(entry, of: root, turns: turns, startupGrace: startupGrace, launchTime: launchTime, hookReach: hookReach, verdicts: verdicts) {
    case .cliOwn, .hookShell: return .cliOwn
    case .work: return .work
    case .longLived(let isFromLaunch):
      // What a long-lived helper started is walked as work, but for one from launch itself (`backgroundProcesses`).
      let own = ProcessSnapshotEntry(pid: orphan.process.pid, parent: 1, startMicroseconds: orphan.process.startMicroseconds, name: "")
      return isFromLaunch && launchTime.contains(own, of: root) ? .leftOut : .work
    case .unseen: return .leftOut
    }
  }

  /// The orphans retire never ends (lane-mark12 item 2): each one of the CLI's own trees (`orphanClass`), and each one whose origin no record keeps. headed-mark2 finding 5:
  /// the owner's Stop hook ran a nested `claude`, whose own 330 s hook outlived that tree, left the CLI's tree, and got SIGTERM at retire. Holding the rotation for one protected
  /// nothing: retire spares it, so it outlives the rotation either way, and Claude itself never waits for one (its Stop phase ends when its own direct hooks end). Held, it only
  /// stalled: a 5-minute wait, a rollback, a hold until Rotate Anyway, every night. So no look lists one: no wait, no hold, no banner, no ask. One of the agent's work keeps the
  /// work rules (`workOrphans`); one of a startup child or Corc's helper ends with the tree, as before.
  ///
  /// git's background helpers are never spared (lane-mark15 item 1, Chase's ruling of 2026-11-06): they end with the old CLI. `isGitHelper` reads each orphan now.
  public static func sparedOrphans(
    _ orphans: [TrackedProcessTree.Orphan], root: ProcessSnapshotEntry, turns: AgentTurnWindows, startupGrace: TimeInterval = startupGrace,
    launchTime: LaunchTimeProcesses = LaunchTimeProcesses(), hookReach: AgentTurnWindows.HookReach? = nil, verdicts: ChildVerdicts = ChildVerdicts(),
    isGitHelper: (Int32) -> Bool = ProtectedOperationScan.isGitHelper(_:)
  ) -> [ProcessStartIdentity] {
    orphans.filter { orphan in
      !isGitHelper(orphan.process.pid)
        && orphanClass(orphan, root: root, turns: turns, startupGrace: startupGrace, launchTime: launchTime, hookReach: hookReach, verdicts: verdicts) == .cliOwn
    }.map(\.process)
  }

  /// Whether `pid` runs one of git's background helpers now (`GitBackgroundHelper`); false when it can't be read.
  public static func isGitHelper(_ pid: Int32) -> Bool {
    processName(of: pid).map { GitBackgroundHelper.isHelper(pid: pid, name: $0) } ?? false
  }

  /// The orphans of the agent's work that still run (lane-mark11 item 2, review-mark3 R4-4: a daemonized dev server whose wrapper ended). They keep the work rules: the looks list
  /// them beside `backgroundProcesses`, so one holds below the mark and is named, and a run at the mark stops one only from its begin list, as Rotate Anyway does. Unlisted, retire
  /// ended it unnamed. `name`: each one's executable name, read now; nil leaves it out (gone). One of git's background helpers is never listed (lane-mark15 item 1).
  public static func workOrphans(
    _ orphans: [TrackedProcessTree.Orphan], root: ProcessSnapshotEntry, turns: AgentTurnWindows, startupGrace: TimeInterval = startupGrace,
    launchTime: LaunchTimeProcesses = LaunchTimeProcesses(), hookReach: AgentTurnWindows.HookReach? = nil, verdicts: ChildVerdicts = ChildVerdicts(),
    name: (Int32) -> String? = ProtectedOperationScan.processName(of:), isGitHelper: (Int32) -> Bool = ProtectedOperationScan.isGitHelper(_:)
  ) -> [ProtectedOperation] {
    orphans.compactMap { orphan in
      let found = orphanClass(orphan, root: root, turns: turns, startupGrace: startupGrace, launchTime: launchTime, hookReach: hookReach, verdicts: verdicts)
      return found == .work && !isGitHelper(orphan.process.pid) ? orphanOperation(orphan, name: name) : nil
    }
  }

  /// `orphan` as a rotation names it, with launchd its parent; nil once it is gone (`name` has none).
  private static func orphanOperation(_ orphan: TrackedProcessTree.Orphan, name: (Int32) -> String?) -> ProtectedOperation? {
    guard let shown = name(orphan.process.pid) else { return nil }
    return ProtectedOperation(kind: .process, name: shown, pid: orphan.process.pid, parent: 1, startMicroseconds: orphan.process.startMicroseconds)
  }

  /// A running process's executable name (`proc_pidpath`'s last part); nil when it can't be read.
  public static func processName(of pid: Int32) -> String? {
    var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
    let length = Int(proc_pidpath(pid, &buffer, UInt32(buffer.count)))
    guard length > 0 else { return nil }
    let bytes = buffer.prefix(min(length, buffer.count)).prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
    return URL(fileURLWithPath: String(decoding: bytes, as: UTF8.self)).lastPathComponent
  }

  /// The hooks the CLI started at the end of the agent's last turn that still run (lane-mark6 item 7): each direct child `helpersInFlight` lists as a hook, born at or after that
  /// end, less its CLI's margin (`turnEndLag(for:)`). Claude runs its Stop hooks after the turn's reply, and while one runs it queues what is typed (headed-mark H3: "Press up to edit
  /// queued messages"), so a rotation types nothing until they end. What the CLI started between turns is no hook, and never holds a write (lane-mark8 item 5). None while a turn
  /// runs, or before the first one ended: then there is no such end. Each born within its stamp's reach of that end is marked `isTurnEndHook` (lane-mark13): one of the end's own
  /// batch, which alone Rotate Anyway may end at its click. One a prompt's or another stamp's reach placed near that end waits as before, and ends only at retire.
  public static func stopPhase(
    in snapshot: [ProcessSnapshotEntry], root: Int32, turns: AgentTurnWindows, startupGrace: TimeInterval = startupGrace,
    launchTime: LaunchTimeProcesses = LaunchTimeProcesses(), turnEndLag: TimeInterval? = nil,
    hookReach: AgentTurnWindows.HookReach? = nil, verdicts: ChildVerdicts = ChildVerdicts()
  ) -> [ProtectedOperation] {
    guard let rootEntry = snapshot.first(where: { $0.pid == root }), let end = turns.lastEnd else { return [] }
    let since = end.addingTimeInterval(-max(0, lag(turnEndLag, of: turns)))
    let reach = hookReach ?? AgentTurnWindows.hookReach(for: turns.provider)
    return snapshot.filter { entry in
      entry.pid != root && entry.parent == root && birth(of: entry) >= since
        && directChild(entry, of: rootEntry, turns: turns, startupGrace: startupGrace, launchTime: launchTime, hookReach: hookReach, verdicts: verdicts) == .cliOwn(.hook)
    }.map { operation($0, cliOwn: .hook, isTurnEndHook: turns.isNearTheLastEnd(birth(of: $0), reach: reach)) }
  }

  /// `git` and its helpers (`ProtectedOperation.isGit`) in the CLI's own trees and under a hook shell: the CLI's own git, or one a hook runs (lane-mark3 item 8). Corc never stops
  /// git, and retire would end one that still runs, so these hold as git always did. The tick's scan lists them: the safe point waits, and the banner names git. A run's wait for
  /// the CLI's own never goes on past one: it goes back to its banner instead. Corc's own helper's tree is left out, as `backgroundProcesses` leaves it out. `backgroundProcesses`
  /// lists the git in the agent's work and under a long-lived helper, so no `git` is listed twice. A startup child's tree is walked for git too, but not one from launch: a `git`
  /// under a startup server that is also from launch is in no list (review-mark P3, a known gap).
  public static func ownGit(
    in snapshot: [ProcessSnapshotEntry], root: Int32, turns: AgentTurnWindows, startupGrace: TimeInterval = startupGrace,
    launchTime: LaunchTimeProcesses = LaunchTimeProcesses(),
    hookReach: AgentTurnWindows.HookReach? = nil, verdicts: ChildVerdicts = ChildVerdicts()
  ) -> [ProtectedOperation] {
    guard let rootEntry = snapshot.first(where: { $0.pid == root }) else { return [] }
    let children = Dictionary(grouping: snapshot.filter { $0.pid != root }, by: \.parent)
    var found: [ProtectedOperation] = []
    func walk(_ entry: ProcessSnapshotEntry) {
      guard entry.name != helperName, !entry.isGitHelper else { return }
      let seen = operation(entry)
      if seen.isGit { found.append(seen) }
      for child in children[entry.pid] ?? [] { walk(child) }
    }
    for child in children[root] ?? [] {
      switch directChild(child, of: rootEntry, turns: turns, startupGrace: startupGrace, launchTime: launchTime, hookReach: hookReach, verdicts: verdicts) {
      case .cliOwn, .hookShell: walk(child)
      // A startup child's git, as before this rule (lane-mark3 item 8), but for one from launch: review-mark P3, a known gap.
      case .unseen where child.name != helperName && !launchTime.contains(child, of: rootEntry): walk(child)
      case .unseen, .longLived, .work: continue
      }
    }
    return found
  }

  /// The margin a scan gives `turns`: the one it was handed (a test's fake CLI), or their CLI's own (`turnEndLag(for:)`).
  private static func lag(_ given: TimeInterval?, of turns: AgentTurnWindows) -> TimeInterval {
    given ?? turnEndLag(for: turns.provider)
  }

  /// `entry` as a rotation names it, with its start time (a run's per-process records key by it, lane-mark9 item 5); `cliOwn`: what the CLI started it as, for one of its own.
  private static func operation(_ entry: ProcessSnapshotEntry, cliOwn: CLIOwnKind? = nil, isTurnEndHook: Bool = false) -> ProtectedOperation {
    ProtectedOperation(
      kind: .process, name: entry.name, pid: entry.pid, parent: entry.parent, cliOwn: cliOwn, startMicroseconds: entry.startMicroseconds, isTurnEndHook: isTurnEndHook)
  }

  /// When `entry` was born, on the wall clock its start time reads (`ProcessStartIdentity.startMicroseconds`: microseconds since 1970).
  static func birth(of entry: ProcessSnapshotEntry) -> Date {
    Date(timeIntervalSince1970: Double(entry.startMicroseconds) / 1_000_000)
  }

  /// A direct child the CLI started as it started (lane-mark13 item 8a): within `grace` of its own start, and neither inside one of its agents' tool calls (a call reaching past its
  /// end record by that record's reach: `AgentTurnWindows.isInsideAToolCall`, headed-mark4 Q3) nor within its stamp's reach of an agent's end (`isNearAnAgentsEnd`: a turn's
  /// `Stop` or `StopFailure`, a sub-agent's or teammate's, Codex's `task_complete` for its `notify`). Those the windows place as any other. Read live only until the child's
  /// verdict settles (`ChildVerdicts`, lane-mark14 item 1): the windows drop old calls, turns and stamps, and the answer must not change once they do.
  static func isStartupChild(
    _ entry: ProcessSnapshotEntry, of root: ProcessSnapshotEntry, grace: TimeInterval, turns: AgentTurnWindows, reach: AgentTurnWindows.HookReach
  ) -> Bool {
    guard entry.startMicroseconds >= root.startMicroseconds,
      entry.startMicroseconds - root.startMicroseconds <= UInt64(max(0, grace) * 1_000_000)
    else { return false }
    let born = birth(of: entry)
    return !turns.isInsideAToolCall(born, reach: reach) && !turns.isNearAnAgentsEnd(born, reach: reach)
  }

  /// A `codex` root's own code-mode host: its direct child, from the root's own folder (review-cxw L5).
  private static func isCodeModeHost(_ entry: ProcessSnapshotEntry, of root: ProcessSnapshotEntry) -> Bool {
    entry.parent == root.pid && root.name == codexName && entry.name == codexCodeModeHostName && entry.folder != nil && entry.folder == root.folder
  }

  /// Whether `entry`, a direct child of `root`, is the sleep inhibitor the CLI started for itself. All of:
  /// its executable is the system's `/usr/bin/caffeinate`, by name and by folder; it is in the root's own
  /// process group; and its arguments are exactly `caffeinate -i -t <seconds>`, with no command to run.
  /// Claude keeps it for 30 s after a turn ends, so no rotation waits for it (`helpersInFlight`).
  ///
  /// The group is what keeps a command of the agent's out. Claude starts every Bash-tool shell, foreground or
  /// background, as the leader of a session of its own (`detached` in its shell provider; seen in live
  /// trees), and a process can't join a group of another session. So a `caffeinate` the agent ran is in
  /// another group — also when its shell `exec`ed it, which makes it a direct child of the CLI too — and it
  /// still holds. So does anything this can't read: an entry with no folder, no group or no arguments is read by
  /// when it was born, as any other direct child is (`directChild`).
  static func isOwnSleepInhibitor(_ entry: ProcessSnapshotEntry, of root: ProcessSnapshotEntry) -> Bool {
    guard entry.parent == root.pid, entry.name == sleepInhibitorName,
      entry.folder == sleepInhibitorFolder,
      let group = entry.processGroup, group == root.processGroup,
      let arguments = entry.arguments, arguments.count == 4
    else { return false }
    let seconds = arguments[3]
    return (arguments[0] as NSString).lastPathComponent == sleepInhibitorName && arguments[1] == "-i"
      && arguments[2] == "-t" && !seconds.isEmpty && seconds.utf8.allSatisfy { (0x30...0x39).contains($0) }
  }

  /// Every process under `root` now, the root first. A process that can't be read (gone, a zombie,
  /// another user's) is left out. Bounded to `limit` processes.
  public static func snapshot(root: Int32, limit: Int = 512) -> [ProcessSnapshotEntry] {
    guard let rootEntry = entry(pid: root, parent: getppid(), root: root) else { return [] }
    var entries = [rootEntry]
    var queue = [root]
    var seen: Set<Int32> = [root]
    while let parent = queue.first, entries.count < limit {
      queue.removeFirst()
      for pid in ProcessTable.children(of: parent) where seen.insert(pid).inserted {
        guard let child = entry(pid: pid, parent: parent, root: root) else { continue }
        entries.append(child)
        queue.append(pid)
        if entries.count >= limit { break }
      }
    }
    return entries
  }

  private static func entry(pid: Int32, parent: Int32, root: Int32) -> ProcessSnapshotEntry? {
    guard let identity = ProcessStartIdentity.read(pid: pid) else { return nil }
    var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
    let name: String
    var folder: String?
    let length = Int(proc_pidpath(pid, &buffer, UInt32(buffer.count)))
    if length > 0 {
      // The path's own length, bounded by the buffer and its first NUL.
      let bytes = buffer.prefix(min(length, buffer.count)).prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
      let executable = URL(fileURLWithPath: String(decoding: bytes, as: UTF8.self))
      name = executable.lastPathComponent
      folder = executable.deletingLastPathComponent().path
    } else {
      name = "process \(pid)"
    }
    // Only a direct child of the root named as the sleep inhibitor, and a `git` (its helpers, lane-mark15 item 1), are told by their arguments: one more read for each of those,
    // none for the rest of the tree.
    let arguments = (parent == root && name == sleepInhibitorName) || name == "git" ? ProcessTable.arguments(of: pid) : nil
    return ProcessSnapshotEntry(
      pid: pid, parent: parent, startMicroseconds: identity.startMicroseconds, name: name, folder: folder,
      processGroup: identity.processGroupID, arguments: arguments)
  }

  // MARK: The git index lock

  /// The folder's git directory (`git rev-parse --absolute-git-dir`): an Own copy keeps its index under
  /// the main repository's `.git/worktrees/<name>/`. nil outside a repository or when git fails.
  /// Blocks up to 5 s; run it off the main thread.
  public static func gitDirectory(of folder: String, git: String = "/usr/bin/git") -> URL? {
    let spec = BoundedProcessSpec(
      executableURL: URL(fileURLWithPath: git), arguments: ["-c", "core.fsmonitor=false", "rev-parse", "--absolute-git-dir"],
      environment: ["PATH": "/usr/bin:/bin", "GIT_OPTIONAL_LOCKS": "0", "GIT_NO_LAZY_FETCH": "1", "GIT_ALLOW_PROTOCOL": "none"],
      workingDirectory: URL(fileURLWithPath: folder, isDirectory: true), standardInput: Data(), inputEnd: .afterInput,
      timeout: 5, killGrace: 0.5, stdoutLimit: 16 * 1024, stderrLimit: 4 * 1024)
    let result = BoundedProcess().runBlocking(spec, control: BoundedProcessControl(), hooks: BoundedProcessHooks())
    guard !result.wasStopped, result.exitStatus == 0 else { return nil }
    // Without the one line break that git added: the folder's own name can end in another.
    let line = result.stdout.last == UInt8(ascii: "\n") ? result.stdout.dropLast() : result.stdout
    let path = String(decoding: line, as: UTF8.self)
    guard path.hasPrefix("/") else { return nil }
    return URL(fileURLWithPath: path, isDirectory: true)
  }

  /// The lock git holds while it writes the index; nil when there is none.
  public static func indexLock(in gitDirectory: URL) -> ProtectedOperation? {
    let lock = gitDirectory.appendingPathComponent("index.lock", isDirectory: false)
    guard FileManager.default.fileExists(atPath: lock.path) else { return nil }
    return ProtectedOperation(kind: .gitIndexLock, name: lock.path)
  }
}
