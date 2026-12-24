import CommandOSShell
import Foundation
import OrchestrationCore
import PlaybookCore
import SessionAllocation
import WorktreeCore
import XCTest

@testable import PlaybookRunner

/// The engine wired the way the app wires it — the real scanner, `LivePlaybookRunSteps`, git copies,
/// `BoundedProcess` — against a temp repository, with a fake Claude (a `/bin/sh` script replaying
/// PB0's init event). Run Now ends with its findings, a notice, and no copy left behind.
@MainActor
final class PlaybookEngineLiveStepsTests: XCTestCase {
  private var scratch: PB2bScratch!
  private var repo: URL!
  private let account = ServiceFixture.account
  private static let cwdMarker = "@@LAUNCH-FOLDER@@"

  override func setUp() async throws {
    executionTimeAllowance = 60
    scratch = try PB2bScratch()
    repo = try scratch.makeRepo(files: [
      ".commandos/playbooks/audit/PLAYBOOK.md": "---\nrole: Reviewer\nschedule: manual\nmodel: haiku\n---\nRead README.md.\n",
    ])
    try FileManager.default.createDirectory(at: scratch.url("claude-home"), withIntermediateDirectories: true)
    var initEvent = try PB0Evidence.pinnedInit()
    initEvent["cwd"] = Self.cwdMarker
    try Data((try PB0Evidence.line(initEvent)) + Data("\n".utf8)).write(to: scratch.url("init.json"))
    let result: [String: Any] = [
      "type": "result", "subtype": "success", "is_error": false, "result": ServiceFixture.report(title: "Thin README"),
      "num_turns": 2, "permission_denials": [],
    ]
    try Data((try PB0Evidence.line(result)) + Data("\n".utf8)).write(to: scratch.url("result.json"))
  }

  override func tearDown() async throws {
    if let repo, let scratch {
      let copy = PathIdentity.canonical(scratch.url("repo.worktrees/playbook-audit").path)
      _ = PB2bScratch.status("git worktree unlock '\(copy)' ; git worktree remove --force '\(copy)'", in: repo)
      scratch.remove()
    }
  }

  private func agent() throws -> URL {
    let script = """
      #!/bin/sh
      if [ "$1" = "--version" ]; then echo "2.1.286 (Claude Code)"; exit 0; fi
      cat > /dev/null
      sed "s|\(Self.cwdMarker)|$(pwd -P)|" '\(scratch.url("init.json").path)'
      cat '\(scratch.url("result.json").path)'
      """
    let url = scratch.url("bin/claude")
    try scratch.write(script, to: url, executable: true)
    return url
  }

  func testRunNowThroughTheLiveStepsRecordsFindingsNotifiesAndLeavesNoCopy() async throws {
    let launch = ProcessLaunchEnvironment(base: PB2bScratch.environment)
    let copies = GitPlaybookCopies(launchEnvironment: launch)
    let accounts = [AgentAccount(subscription: account, executablePath: try agent().path, configHome: scratch.url("claude-home").path)]
    let usage = FakeUsage()
    let timeZone = ServiceFixture.timeZone
    let dependencies = PlaybookEngineDependencies(
      folder: PlaybookDataFolder(dataFolder: scratch.url("CommandOS")),
      scanner: PlaybookLibraryScanner(launchEnvironment: launch), copies: copies, usage: usage,
      accounts: accounts.map(\.subscription),
      makeSteps: { request, lock, decide in
        LivePlaybookRunSteps(
          environment: PlaybookRunEnvironment(
            lock: lock, copies: copies, launchEnvironment: launch, accounts: accounts, defaultClaudeConfigHome: nil,
            timeZone: timeZone),
          request: request, decide: decide)
      },
      timeZone: timeZone, socketDirectory: scratch.url("cc-socks").path)
    let repo = try XCTUnwrap(self.repo)
    let engine = PlaybookEngine(dependencies: dependencies, recents: { [repo] })
    var notices: [PlaybookNotice] = []
    engine.onNotice = { notices.append($0) }
    await engine.start()
    let key = PlaybookKey(repository: PathIdentity.canonical(repo.path), projectSubpath: "", id: "audit")
    XCTAssertEqual(engine.snapshot.projects.first?.rows.first?.chip, .off)

    try await engine.runNow(key)
    await engine.waitUntilIdle()

    let runs = await engine.runs(of: key)
    let record = try XCTUnwrap(runs.first)
    XCTAssertEqual(record.outcome, PlaybookRunOutcome(.completed(FindingsCounts(
      new: 1, reopened: 0, stillOpen: 0, resolved: 0, notRechecked: 0, notSent: 0))))
    XCTAssertEqual(record.projectFolder, repo.path)
    XCTAssertEqual(record.copy?.status, .removed)
    XCTAssertEqual(notices.map(\.title), ["audit: 1 new · 1 open"])
    let held = try await engine.heldCopies()
    XCTAssertEqual(held, [])
    XCTAssertFalse(FileManager.default.fileExists(atPath: scratch.url("repo.worktrees/playbook-audit").path))
    let detail = try await engine.runDetail(key, runID: record.runID)
    XCTAssertEqual(detail?.findings?.new.map(\.title), ["Thin README"])
    XCTAssertEqual(detail?.report?.contains("Report."), true)
    XCTAssertEqual(engine.snapshot.projects.first?.rows.first?.lastRun?.runID, record.runID)
  }
}
