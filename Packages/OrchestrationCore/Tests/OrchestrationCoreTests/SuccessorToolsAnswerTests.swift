import AgentSignalsCore
import Foundation
@testable import OrchestrationCore
import SessionAllocation
import XCTest

/// K1 (10-23 QA T2): a rotation's successor launched WITH CommandOS's message tools, but its kickoff said "This
/// session has no Corc message tools." The kickoff's answer (`launchesWithMessageTools`) and the launch's
/// (`prepareLaunch`) are two reads of the CLI version, about 15 ms apart. Claude rewrites its own binary at the same
/// version (on 2026-10-26 the installed `claude.exe` was a new file at 09:17 and still printed 2.1.310), and the
/// version cache keys a binary by its modification date: the first read after a rewrite was a miss — "version
/// unknown", writes paused, no tools — and its background check (about 7 ms) filled the cache before the second read.
/// Real cache, real runner on a real program, real gate, real parts; the reads are the planner's
/// (`AgentAutomationLaunchPlanner.launchVersion`, off the main thread).
final class SuccessorToolsAnswerTests: XCTestCase {
  private var folder: URL!
  private var cli: String { folder.appendingPathComponent("claude").path }
  private let environment: @Sendable () -> [String: String] = { ["PATH": "/usr/bin:/bin"] }

  override func setUpWithError() throws {
    folder = URL(fileURLWithPath: "/private/tmp/k1-tools-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try install(modified: Date(timeIntervalSinceNow: -3_600))
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: folder)
  }

  /// ⟲ K1: after a same-version rewrite, the kickoff's answer and the launch's are the same — the tools.
  func testASameVersionRewriteGivesTheKickoffAndTheLaunchOneAnswer() throws {
    let checks = AgentCLIChecks()
    XCTAssertEqual(checks.version(executablePath: cli, environment: environment()), "2.1.310 (Claude Code)")
    XCTAssertTrue(messageTools(checks), "the panes launched before the rewrite have the tools")
    // Claude reinstalls itself at the same version: a new file, a new modification date.
    try install(modified: Date())
    let kickoff = messageTools(checks)
    waitForTheCache(checks)
    let launch = messageTools(checks)
    XCTAssertTrue(launch, "the launch built the server")
    XCTAssertEqual(kickoff, launch, "the kickoff said \(kickoff ? "tools" : "no tools"); the launch built the server")
  }

  /// ⟲ K1c: a launch off the main thread right after the rewrite — a New Session's — reads the version, never a miss:
  /// its pane would otherwise run without writes, message tools or team hooks for its life.
  func testALaunchRightAfterARewriteReadsTheVersion() throws {
    let checks = AgentCLIChecks()
    XCTAssertEqual(checks.version(executablePath: cli, environment: environment()), "2.1.310 (Claude Code)")
    try install(modified: Date())
    XCTAssertEqual(checks.launchVersion(executablePath: cli, mayWait: true, environment: environment), "2.1.310 (Claude Code)")
  }

  /// A check that times out or fails is no version: writes off, as before (fail closed). The main thread never waits.
  func testACheckThatTimesOutIsNoVersionAndTheMainThreadNeverWaits() {
    let stopped = AgentCLIChecks(run: { _, _, _ in (nil, "") })
    XCTAssertNil(stopped.launchVersion(executablePath: cli, mayWait: true, environment: environment))
    XCTAssertEqual(
      SignalSupport.automation(codexWritesEnabled: false).writeGate(provider: .claude, version: nil),
      .paused(.versionUnknown(.claude)))
    let release = DispatchSemaphore(value: 0)
    let slow = AgentCLIChecks(run: { _, _, _ in
      _ = release.wait(timeout: .now() + 5)
      return (0, "2.1.310 (Claude Code)")
    })
    let asked = Date()
    XCTAssertNil(slow.launchVersion(executablePath: cli, mayWait: false, environment: environment))
    XCTAssertLessThan(Date().timeIntervalSince(asked), 1, "the cache read waited for the check")
    release.signal()
  }

  /// ⟲ review-kickoff MUST-1: a launch's facts keep the version its gate read — also after its journal refused the
  /// start — so its pane's signals start from it, never from a cache a rewrite emptied since.
  func testTheLaunchFactsKeepTheVersionTheGateRead() {
    let facts = AgentLaunchFacts(
      provider: .claude, writeGate: .allowed, lineage: .usable, hasTeamHooks: true, cliVersion: "2.1.310 (Claude Code)")
    XCTAssertEqual(facts.cliVersion, "2.1.310 (Claude Code)")
    XCTAssertEqual(facts.recordRefused(.other("refused")).cliVersion, "2.1.310 (Claude Code)")
  }

  // MARK: One answer (K1b)

  /// ⟲ K1b: the launch starts only with the tools its kickoff named — the rotation's one answer — either way.
  func testTheLaunchStartsOnlyWithTheToolsItsKickoffNamed() {
    let withTools = parts(gate: .allowed)
    let without = parts(gate: .paused(.versionUnknown(.claude)))
    XCTAssertTrue(withTools.mcpServer)
    XCTAssertFalse(without.mcpServer)
    XCTAssertNil(KickoffToolsMismatch.of(kickoffNamesTools: true, launch: withTools))
    XCTAssertNil(KickoffToolsMismatch.of(kickoffNamesTools: false, launch: without))
    XCTAssertEqual(KickoffToolsMismatch.of(kickoffNamesTools: true, launch: without), .startsWithoutThem)
    XCTAssertEqual(
      KickoffToolsMismatch.of(kickoffNamesTools: false, launch: withTools), .startsWithThem,
      "a successor told it has no tools started with them")
  }

  /// ⟲ K1b over the 10-23 trigger: had the kickoff still read a miss, the launch that found the version would be
  /// refused — never a successor whose kickoff and tools disagree.
  func testAKickoffThatReadAMissNeverStartsATooledSuccessor() throws {
    let checks = AgentCLIChecks()
    _ = checks.version(executablePath: cli, environment: environment())
    try install(modified: Date())
    let kickoff = parts(version: checks.cachedVersion(executablePath: cli, environment: environment))
    waitForTheCache(checks)
    let launch = parts(version: checks.launchVersion(executablePath: cli, mayWait: true, environment: environment))
    XCTAssertEqual(KickoffToolsMismatch.of(kickoffNamesTools: kickoff.mcpServer, launch: launch), .startsWithThem)
  }

  // MARK: Support

  /// What the planner's ask and its `prepareLaunch` compute for a Claude launch's message tools, off the main thread.
  private func messageTools(_ checks: AgentCLIChecks) -> Bool {
    parts(version: checks.launchVersion(executablePath: cli, mayWait: true, environment: environment)).mcpServer
  }

  private func parts(version: String?) -> AutomationLaunchArguments.Parts {
    parts(
      gate: SignalSupport.automation(codexWritesEnabled: false)
        .writeGate(provider: .claude, version: version),
      version: version)
  }

  private func parts(gate: WriteGate, version: String? = "2.1.310") -> AutomationLaunchArguments.Parts {
    .forLaunch(
      provider: .claude, usesClaudeStatusLine: true, messagesEnabled: true, writeGate: gate, cliVersion: version,
      codexNoticesParse: false, lineage: .usable, userMayDefineServer: false)
  }

  /// A fake `claude` that prints 2.1.310, written beside and renamed over the old one, as an installer does.
  private func install(modified: Date) throws {
    let staged = folder.appendingPathComponent("claude.new")
    try Data("#!/bin/sh\necho '2.1.310 (Claude Code)'\n".utf8).write(to: staged)
    try FileManager.default.setAttributes([.posixPermissions: 0o700, .modificationDate: modified], ofItemAtPath: staged.path)
    guard rename(staged.path, cli) == 0 else { throw CocoaError(.fileWriteUnknown) }
  }

  /// Bounded: the background check runs a real program.
  private func waitForTheCache(_ checks: AgentCLIChecks) {
    let deadline = Date().addingTimeInterval(5)
    while checks.cachedVersion(executablePath: cli, environment: environment) == nil, Date() < deadline {
      usleep(5_000)
    }
  }
}
