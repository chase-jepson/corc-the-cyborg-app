import CommandOSShell
import Foundation
import OrchestrationCore
import PlaybookCore
import SessionAllocation
import WorktreeCore
import XCTest

@testable import PlaybookRunner

/// Opt-in live check: one real, tiny Claude audit (haiku) through the WHOLE pipeline — stores, copy,
/// pinned argv, init attestation, fence and memory checks, findings, rollback — on a scratch
/// repository under /private/tmp. It spends real subscription usage, so it runs only when asked:
///
///   COMMANDOS_LIVE_PIPELINE=1 COMMANDOS_LIVE_CLAUDE=<absolute path to claude> \
///     swift test --filter PlaybookRunLiveTests
///
/// The account is Claude's own default home (`~/.claude`), so no `CLAUDE_CONFIG_DIR` is set.
final class PlaybookRunLiveTests: XCTestCase {
  func testOneRealAuditRunsEndToEnd() async throws {
    let environment = ProcessInfo.processInfo.environment
    guard environment["COMMANDOS_LIVE_PIPELINE"] == "1", let claude = environment["COMMANDOS_LIVE_CLAUDE"],
      claude.hasPrefix("/")
    else { throw XCTSkip("live Claude audit: set COMMANDOS_LIVE_PIPELINE=1 and COMMANDOS_LIVE_CLAUDE") }
    let scratch = try PB2bScratch()
    let repo = try scratch.makeRepo(files: [
      "README.md": "# Demo\n\nTODO: explain how to install this.\n",
      ".commandos/playbooks/live/PLAYBOOK.md": """
        ---
        role: Documentation reviewer
        target: README.md
        schedule: manual
        model: haiku
        time-limit: 5m
        ---
        Read README.md once with the Read tool. Report at most one low-severity finding about it.
        Keep the report under 40 words.

        """,
    ])
    let copyPath = PathIdentity.canonical(scratch.url("repo.worktrees/playbook-live").path)
    defer {
      _ = PB2bScratch.status("git worktree unlock '\(copyPath)' ; git worktree remove --force '\(copyPath)'", in: repo)
      scratch.remove()
    }
    let lock = try XCTUnwrap(try SchedulerLock.tryAcquire(in: PlaybookDataFolder(dataFolder: scratch.url("CommandOS"))))
    defer { lock.release() }
    let home = NSHomeDirectory() + "/.claude"
    let account = Subscription(provider: .claude, workspace: .personal)
    let runEnvironment = PlaybookRunEnvironment(
      lock: lock, copies: GitPlaybookCopies(launchEnvironment: ProcessLaunchEnvironment(base: PB2bScratch.environment)),
      launchEnvironment: ProcessLaunchEnvironment(base: PB2bScratch.environment),
      accounts: [AgentAccount(subscription: account, executablePath: claude, configHome: home)],
      defaultClaudeConfigHome: home)
    let key = PlaybookKey(repository: PathIdentity.canonical(repo.path), projectSubpath: "", id: "live")
    let request = PlaybookRunRequest(key: key, project: repo, trigger: .runNow, slot: nil, dayKey: "live")
    let steps = LivePlaybookRunSteps(
      environment: runEnvironment, request: request, decide: { _, _ in .run(account: account, model: "haiku") },
      timeLimitOverride: 180)

    let report = await PlaybookRun.run(request, steps: steps, control: PlaybookRunControl())

    guard case .finished(let record) = report else { return XCTFail("\(report)") }
    let summary = [
      "outcome=\(String(describing: record.outcome))", "copy=\(String(describing: record.copy?.status))",
      "fence=\(record.fenceProblems)", "denied=\(record.permissionDenials)", "warnings=\(record.warnings)",
      "cli=\(record.cliVersion ?? "-")", "seconds=\(Int((record.endedAt ?? record.startedAt).timeIntervalSince(record.startedAt)))",
    ]
    print("LIVE-PIPELINE " + summary.joined(separator: " "))
    XCTAssertEqual(record.outcome?.isFenceBreach, false)
    guard case .completed = record.outcome?.result else { return XCTFail("not completed: \(summary)") }
    XCTAssertEqual(record.copy?.status, .removed)
    XCTAssertFalse(FileManager.default.fileExists(atPath: copyPath))
    XCTAssertNotEqual(PB2bScratch.status("git rev-parse --verify --quiet refs/heads/cos/playbook-live", in: repo), 0)
    for store in AuditMemoryStores.auditOnlyStores(configHome: home, copy: try XCTUnwrap(record.copy?.worktree)) {
      XCTAssertFalse(FileManager.default.fileExists(atPath: store.path), "the audit wrote \(store.lastPathComponent)")
    }
  }
}
