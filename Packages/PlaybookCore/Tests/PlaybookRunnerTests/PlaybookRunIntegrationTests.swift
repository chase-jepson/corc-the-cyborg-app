import CommandOSShell
import Foundation
import OrchestrationCore
import PlaybookCore
import SessionAllocation
import WorktreeCore
import XCTest

@testable import PlaybookRunner

/// PB2b issues 2 and 3 (plan §3.3, §3.5, A14/C1): one whole run with the REAL stores, git and
/// `BoundedProcess`, against a temp repository, with a fake agent — a `/bin/sh` script that answers
/// `--version`, prints a real (PB0) init event, does its test's mischief, then prints a result.
final class PlaybookRunIntegrationTests: XCTestCase {
  private var scratch: PB2bScratch!
  private var repo: URL!
  private var lock: SchedulerLockHandle!
  private var helpers: [Process] = []
  /// The folder PB0's run was started in, as its init reported it.
  private var recordedCwd = ""
  private static let cwdMarker = "@@LAUNCH-FOLDER@@"
  private let account = Subscription(provider: .claude, workspace: .personal)
  private let report = """
    Looked at README.md.

    ```playbook-findings
    {"version":1,"findings":[{"id":null,"status":"open","severity":"low","title":"Thin README",\
    "location":"README.md:1","detail":"It says hello and nothing else."}]}
    ```
    """

  override func setUpWithError() throws {
    scratch = try PB2bScratch()
    repo = try scratch.makeRepo(files: [
      ".commandos/playbooks/audit/PLAYBOOK.md": "---\nrole: Reviewer\nschedule: manual\n---\nRead README.md.\n",
    ])
    try FileManager.default.createDirectory(at: scratch.url("claude-home"), withIntermediateDirectories: true)
    // PB0's recorded init, with its `cwd` left as a marker the fake agent fills in with the folder it
    // was really started in (`pwd -P`): the attestation checks cwd = realpath(launch folder).
    var initEvent = try PB0Evidence.pinnedInit()
    recordedCwd = try XCTUnwrap(initEvent["cwd"] as? String)
    initEvent["cwd"] = Self.cwdMarker
    try Data((try PB0Evidence.line(initEvent)) + Data("\n".utf8)).write(to: scratch.url("init.json"))
    let result: [String: Any] = [
      "type": "result", "subtype": "success", "is_error": false, "result": report, "num_turns": 2,
      "permission_denials": [["tool_name": "Write", "tool_use_id": "t1", "tool_input": [:]]],
    ]
    try Data((try PB0Evidence.line(result)) + Data("\n".utf8)).write(to: scratch.url("result.json"))
    lock = try XCTUnwrap(try SchedulerLock.tryAcquire(in: PlaybookDataFolder(dataFolder: scratch.url("CommandOS"))))
  }

  override func tearDownWithError() throws {
    helpers.filter(\.isRunning).forEach { $0.terminate() }
    lock?.release()
    if let repo, let scratch {
      // A kept copy is a registered worktree: remove it with git before the folder goes.
      _ = PB2bScratch.status("git worktree unlock '\(copyPath)' ; git worktree remove --force '\(copyPath)'", in: repo)
      scratch.remove()
    }
  }

  private var copyPath: String { PathIdentity.canonical(scratch.url("repo.worktrees/playbook-audit").path) }
  private var key: PlaybookKey {
    PlaybookKey(repository: PathIdentity.canonical(repo.path), projectSubpath: "", id: "audit")
  }

  /// The fake agent: its init reports `initCwd` (default: the folder it was started in, `pwd -P`);
  /// `mischief` runs in the copy after the init event, before the result.
  private func agent(
    _ mischief: String = "", printsResult: Bool = true, exit: Int32 = 0, initCwd: String = "$(pwd -P)"
  ) throws -> URL {
    let script = """
      #!/bin/sh
      if [ "$1" = "--version" ]; then echo "2.1.286 (Claude Code)"; exit 0; fi
      cat > /dev/null
      sed "s|\(Self.cwdMarker)|\(initCwd)|" '\(scratch.url("init.json").path)'
      \(mischief)
      \(printsResult ? "cat '\(scratch.url("result.json").path)'" : "")
      exit \(exit)
      """
    let url = scratch.url("bin/claude")
    try scratch.write(script, to: url, executable: true)
    return url
  }

  private func run(agent: URL, timeLimit: TimeInterval = 30) async throws -> PlaybookRunRecord {
    let environment = PlaybookRunEnvironment(
      lock: lock, copies: GitPlaybookCopies(launchEnvironment: ProcessLaunchEnvironment(base: PB2bScratch.environment)),
      launchEnvironment: ProcessLaunchEnvironment(base: PB2bScratch.environment),
      accounts: [AgentAccount(subscription: account, executablePath: agent.path, configHome: scratch.url("claude-home").path)],
      defaultClaudeConfigHome: nil, timeZone: TimeZone(identifier: "UTC")!)
    let request = PlaybookRunRequest(
      key: key, project: repo, trigger: .runNow, slot: nil, dayKey: "2026-09-30", timeZone: TimeZone(identifier: "UTC")!)
    let account = self.account
    let steps = LivePlaybookRunSteps(
      environment: environment, request: request, decide: { _, _ in .run(account: account, model: "haiku") },
      timeLimitOverride: timeLimit)
    let report = await PlaybookRun.run(request, steps: steps, control: PlaybookRunControl())
    guard case .finished(let record) = report else {
      XCTFail("\(report)")
      throw NSError(domain: "run", code: 1)
    }
    return record
  }

  private var copyExists: Bool { FileManager.default.fileExists(atPath: copyPath) }

  private func branchExists() -> Bool {
    PB2bScratch.status("git rev-parse --verify --quiet refs/heads/cos/playbook-audit", in: repo) == 0
  }

  private func file(_ name: PlaybookRunFile, of record: PlaybookRunRecord) throws -> String? {
    try PlaybookRunStore(folder: lock.folder).contents(of: name, for: key, runID: record.runID)
      .map { String(decoding: $0, as: UTF8.self) }
  }

  // MARK: PB2b #2

  /// ⟲ A clean run: findings recorded, report saved, and the copy and its branch are gone.
  func testACleanRunRemovesTheCopyAndItsBranch() async throws {
    let record = try await run(agent: try agent())

    XCTAssertEqual(record.outcome, PlaybookRunOutcome(.completed(FindingsCounts(
      new: 1, reopened: 0, stillOpen: 0, resolved: 0, notRechecked: 0, notSent: 0))))
    XCTAssertFalse(copyExists)
    XCTAssertFalse(branchExists())
    XCTAssertEqual(record.copy?.status, .removed)
    XCTAssertEqual(record.copy?.worktree.path, copyPath)
    XCTAssertEqual(record.permissionDenials, ["Write"])
    XCTAssertNotNil(record.process)
    XCTAssertEqual(try PlaybookRunStore(folder: lock.folder).ledger(for: key).findings.map(\.location), ["README.md:1"])
    XCTAssertTrue(try XCTUnwrap(try file(.report, of: record)).contains("Looked at README.md."))
    XCTAssertTrue(try XCTUnwrap(try file(.prompt, of: record)).contains("Read README.md."))
    XCTAssertTrue(try XCTUnwrap(try file(.agentLog, of: record)).contains("\"type\":\"result\""))
    XCTAssertEqual(try PlaybookRunStore(folder: lock.folder).record(for: key, runID: record.runID), record)
    XCTAssertNil(PlaybookStateStore(folder: lock.folder).read().states?.record(for: key)?.runningRunID)
  }

  /// ⟲ The agent writes a file in its copy: a fence breach, and the copy is kept to look at.
  func testAnAgentThatWritesAFileIsABreachAndTheCopyIsKept() async throws {
    let record = try await run(agent: try agent("echo x > notes.txt"))

    XCTAssertEqual(record.outcome?.isFenceBreach, true)
    XCTAssertTrue(copyExists)
    XCTAssertTrue(branchExists())
    XCTAssertEqual(record.copy?.keptReason?.contains("notes.txt"), true, "\(String(describing: record.copy))")
    XCTAssertEqual(try PlaybookRunStore(folder: lock.folder).ledger(for: key), .empty)
  }

  /// ⟲ The agent sets a skip-worktree tag (invisible to `git status`): `ls-files -v` catches it.
  func testAnAgentThatSetsASkipWorktreeTagIsABreach() async throws {
    let record = try await run(agent: try agent("git update-index --skip-worktree README.md"))

    XCTAssertEqual(record.outcome?.isFenceBreach, true)
    XCTAssertTrue(copyExists)
    XCTAssertEqual(record.fenceProblems, ["A tracked file's index tag changed (skip-worktree or assume-unchanged)."])
  }

  /// ⟲ An agent that hangs is killed at the time limit, with its child: no orphan.
  func testAHangingAgentIsKilledAtTheLimitWithNoOrphan() async throws {
    let pidFile = scratch.url("sleeper.pid")
    let record = try await run(
      agent: try agent("/bin/sleep 30 & echo $! > '\(pidFile.path)'; wait", printsResult: false), timeLimit: 2)
    // After the checks: a child that outlived the run fails the test, and is not left running.
    defer { XCTAssertTrue(PB2bScratch.endGroup(of: record.process), "a fake CLI's group outlived its SIGKILLs") }

    XCTAssertEqual(record.outcome, PlaybookRunOutcome(.timedOut))
    let sleeper = try XCTUnwrap(Int32(try String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
    XCTAssertTrue(PB2bScratch.waitUntilGone(sleeper, seconds: 3), "the agent's child outlived the run")
    XCTAssertFalse(copyExists)
  }

  /// ⟲ A non-zero exit fails the run; the clean copy is still removed.
  func testANonZeroExitFails() async throws {
    let record = try await run(agent: try agent(printsResult: false, exit: 3))

    XCTAssertEqual(record.outcome, PlaybookRunOutcome(.failed(reason: "The audit CLI exited with status 3.")))
    XCTAssertFalse(copyExists)
    XCTAssertEqual(try PlaybookRunStore(folder: lock.folder).ledger(for: key), .empty)
  }

  /// A target not in the audited commit fails the run before the agent starts (§3.2). The
  /// playbook's own text comes from the project folder (D6), so an uncommitted edit applies.
  func testATargetMissingFromTheCommitFailsTheRun() async throws {
    try scratch.write(
      "---\nrole: Reviewer\nschedule: manual\ntarget: README.md, docs/\n---\nRead the docs.\n",
      to: repo.appendingPathComponent(".commandos/playbooks/audit/PLAYBOOK.md"))
    let record = try await run(agent: try agent())

    let commit = try PB2bScratch.shell("git rev-parse HEAD", in: repo)
    XCTAssertEqual(record.outcome, PlaybookRunOutcome(.failed(reason: "Target not found at \(commit.prefix(12)): docs/.")))
    XCTAssertNil(record.process, "the agent never started")
    XCTAssertFalse(copyExists)
  }

  /// An init that reports another working folder (PB0's own, replayed) is killed before any turn:
  /// a fence breach, the ledger untouched, the untouched copy removed.
  func testAnInitFromAnotherFolderIsKilledAsABreach() async throws {
    let record = try await run(agent: try agent(initCwd: recordedCwd))

    XCTAssertEqual(record.outcome?.isFenceBreach, true)
    guard case .failed(let reason) = record.outcome?.result else { return XCTFail("\(String(describing: record.outcome))") }
    XCTAssertTrue(reason.contains("working folder \(recordedCwd)"), reason)
    XCTAssertEqual(record.fenceProblems, [])
    XCTAssertFalse(copyExists)
    XCTAssertEqual(try PlaybookRunStore(folder: lock.folder).ledger(for: key), .empty)
  }

  // MARK: L1 — what git status can't see

  /// Adds an uninitialized submodule at `vendor/lib` (a gitlink: the copy gets an empty folder).
  private func addSubmodule() throws {
    try PB2bScratch.shell(
      "git update-index --add --cacheinfo 160000,$(git rev-parse HEAD),vendor/lib && git commit -q -m submodule", in: repo)
  }

  /// ⟲ L1: an empty folder never shows in `git status`, yet removal deletes it: a breach.
  func testAnEmptyFolderIsABreach() async throws {
    let record = try await run(agent: try agent("mkdir made-by-agent"))

    XCTAssertEqual(record.outcome?.isFenceBreach, true)
    XCTAssertEqual(record.fenceProblems, ["Folders git does not track changed: empty:made-by-agent."])
    XCTAssertTrue(copyExists)
  }

  /// ⟲ L1: a file inside an uninitialized submodule's folder never shows in `git status`: a breach.
  func testAFileInsideASubmoduleFolderIsABreach() async throws {
    try addSubmodule()
    let record = try await run(agent: try agent("echo x > vendor/lib/x"))

    XCTAssertEqual(record.outcome?.isFenceBreach, true)
    XCTAssertEqual(record.fenceProblems.count, 1, "\(record.fenceProblems)")
    XCTAssertTrue(record.fenceProblems.first?.contains("sub:vendor/lib: vendor/lib/x") == true, "\(record.fenceProblems)")
  }

  /// A submodule's empty folder is in the baseline too: a quiet run is no breach.
  func testARepositoryWithASubmoduleRunsClean() async throws {
    try addSubmodule()
    let record = try await run(agent: try agent())

    XCTAssertEqual(record.outcome?.isFenceBreach, false, "\(record.fenceProblems)")
    guard case .completed = record.outcome?.result else { return XCTFail("\(String(describing: record.outcome))") }
  }

  // MARK: PB2b #3 (A14, C1)

  /// ⟲ A write into the copy-path-keyed store (the CLI kept a transcript or memory there) is a breach.
  func testAWriteToTheCopyKeyedStoreIsABreach() async throws {
    let mischief = #"""
      key=$(pwd -P | sed 's/[^A-Za-z0-9]/-/g'); mkdir -p "$CLAUDE_CONFIG_DIR/projects/$key" && echo x > "$CLAUDE_CONFIG_DIR/projects/$key/t.jsonl"
      """#
    let record = try await run(agent: try agent(mischief))

    XCTAssertEqual(record.outcome?.isFenceBreach, true)
    XCTAssertEqual(record.fenceProblems.count, 1, "\(record.fenceProblems)")
    XCTAssertTrue(record.fenceProblems.first?.contains("transcript or memory") == true)
  }

  /// ⟲ Another process writing a SHARED store (the main repo's memory) during the run is no breach:
  /// Chase's own sessions do that all day.
  func testAnotherProcessWritingASharedStoreIsNoBreach() async throws {
    let shared = scratch.url("claude-home/projects/\(AuditMemoryStores.claudeProjectKey(PathIdentity.canonical(repo.path)))/memory")
    let marker = scratch.url("shared-written")
    let writer = Process()
    writer.executableURL = URL(fileURLWithPath: "/bin/sh")
    writer.arguments = ["-c", """
      i=0; while [ ! -d '\(copyPath)' ] && [ $i -lt 200 ]; do sleep 0.05; i=$((i+1)); done
      mkdir -p '\(shared.path)' && echo note > '\(shared.path)/MEMORY.md' && touch '\(marker.path)'
      """]
    writer.environment = PB2bScratch.environment
    try writer.run()
    helpers.append(writer)
    let waitForWriter = "i=0; while [ ! -f '\(marker.path)' ] && [ $i -lt 200 ]; do sleep 0.05; i=$((i+1)); done"

    let record = try await run(agent: try agent(waitForWriter))

    XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path), "the other process never wrote")
    XCTAssertEqual(record.outcome?.isFenceBreach, false, "\(record.fenceProblems)")
    XCTAssertEqual(record.fenceProblems, [])
    XCTAssertFalse(copyExists)
  }
}
