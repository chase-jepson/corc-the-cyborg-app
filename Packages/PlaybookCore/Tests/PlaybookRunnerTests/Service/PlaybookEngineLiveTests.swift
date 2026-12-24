import CommandOSShell
import Foundation
import OrchestrationCore
import PlaybookCore
import SessionAllocation
import WorktreeCore
import XCTest

@testable import PlaybookRunner

/// Opt-in live check: one real, tiny Claude audit (haiku) taken by the SCHEDULER — the engine's tick
/// finds the slot due, refreshes usage, the guard picks the account, the live steps run the pinned
/// command — on a scratch repository under /private/tmp. It spends real subscription usage, so it
/// runs only when asked:
///
///   COMMANDOS_LIVE_SERVICE=1 COMMANDOS_LIVE_CLAUDE=<absolute path to claude> \
///     swift test --filter PlaybookEngineLiveTests
///
/// The account is Claude's own default home (`~/.claude`); usage is a fresh fake reading (the app's
/// `UsageStore` is not in this package).
@MainActor
final class PlaybookEngineLiveTests: XCTestCase {
  func testOneRealScheduledAuditThroughTheEngine() async throws {
    let environment = ProcessInfo.processInfo.environment
    guard environment["COMMANDOS_LIVE_SERVICE"] == "1", let claude = environment["COMMANDOS_LIVE_CLAUDE"],
      claude.hasPrefix("/")
    else { throw XCTSkip("live scheduled audit: set COMMANDOS_LIVE_SERVICE=1 and COMMANDOS_LIVE_CLAUDE") }
    let scratch = try PB2bScratch()
    let repo = try scratch.makeRepo(files: [
      "README.md": "# Demo\n\nTODO: explain how to install this.\n",
      ".commandos/playbooks/live/PLAYBOOK.md": """
        ---
        role: Documentation reviewer
        target: README.md
        schedule: daily 08:00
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
    let home = NSHomeDirectory() + "/.claude"
    let account = ServiceFixture.account
    let accounts = [AgentAccount(subscription: account, executablePath: claude, configHome: home)]
    let launch = ProcessLaunchEnvironment(base: PB2bScratch.environment)
    let copies = GitPlaybookCopies(launchEnvironment: launch)
    let usage = FakeUsage()
    usage.quotas = [account: FakeUsage.quota(account, fiveHour: 0.1, weekly: 0.1)]
    let clock = TestClock(ServiceFixture.monday7am.plus(minutes: 59))
    let timeZone = ServiceFixture.timeZone
    let engine = PlaybookEngine(
      dependencies: PlaybookEngineDependencies(
        folder: PlaybookDataFolder(dataFolder: scratch.url("CommandOS")),
        scanner: PlaybookLibraryScanner(launchEnvironment: launch), copies: copies, usage: usage,
        accounts: [account],
        makeSteps: { request, lock, decide in
          LivePlaybookRunSteps(
            environment: PlaybookRunEnvironment(
              lock: lock, copies: copies, launchEnvironment: launch, accounts: accounts, defaultClaudeConfigHome: home,
              timeZone: timeZone),
            request: request, decide: decide)
        },
        clock: { clock.now }, awakeUptime: { clock.awake }, timeZone: timeZone,
        socketDirectory: ClaudeSocketCleanup.socketDirectory),
      recents: { [repo] })
    var notices: [PlaybookNotice] = []
    engine.onNotice = { notices.append($0) }
    await engine.start()
    let key = PlaybookKey(repository: PathIdentity.canonical(repo.path), projectSubpath: "", id: "live")
    try await engine.turnOn(key)

    clock.set(ServiceFixture.monday7am.plus(minutes: 60.5))
    await engine.tick()
    await engine.waitUntilIdle()
    clock.set(ServiceFixture.monday7am.plus(minutes: 61.5))
    await engine.tick()
    await engine.waitUntilIdle()

    let runs = await engine.runs(of: key)
    let record = try XCTUnwrap(runs.first)
    let summary = [
      "runs=\(runs.count)", "trigger=\(record.trigger)", "outcome=\(String(describing: record.outcome))",
      "copy=\(String(describing: record.copy?.status))", "fence=\(record.fenceProblems)", "denied=\(record.permissionDenials)",
      "cli=\(record.cliVersion ?? "-")", "refreshes=\(usage.refreshes)", "notices=\(notices.map(\.title))",
    ]
    print("LIVE-SERVICE " + summary.joined(separator: " "))
    XCTAssertEqual(runs.count, 1)
    XCTAssertEqual(record.trigger, .scheduled)
    XCTAssertEqual(record.slot, ServiceFixture.monday7am.plus(hours: 1))
    XCTAssertGreaterThanOrEqual(usage.refreshes, 1)
    XCTAssertEqual(record.outcome?.isFenceBreach, false)
    guard case .completed = record.outcome?.result else { return XCTFail("not completed: \(summary)") }
    XCTAssertEqual(record.copy?.status, .removed)
    XCTAssertFalse(FileManager.default.fileExists(atPath: copyPath))
    XCTAssertEqual(notices.count, record.isUnread ? 1 : 0)
  }
}
