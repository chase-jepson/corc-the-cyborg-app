import AgentStateCore
import CommandOSShell
import Darwin
import Foundation
import SessionRotation
import XCTest
@testable import OrchestrationCore

/// lane-mark13 item 1 (review-mark4 F1, reproduced live: a `git` under the owner's hook died 0.145 s into Rotate Anyway's end): Corc never stops git. Rotate Anyway's end of a
/// Stop-phase hook at the click reads the hook's tree right before each signal it sends (`TrackedProcessTree.GitSparing.wholeTree`), and retire leaves each direct child of the CLI
/// with a `git` in it running (`.eachChild`). Every tree here is real: `/bin/sh` hooks and `/usr/bin/git` reading a pipe this test holds open. Every wait is bounded.
final class RotateAnywayNeverGitTests: XCTestCase {
  private var scratch: URL!
  private var started: [Process] = []
  private var pipes: [Pipe] = []
  private var gits: [ProcessStartIdentity] = []

  override func setUpWithError() throws {
    scratch = URL(fileURLWithPath: "/private/tmp/corc-never-git-\(UUID().uuidString.prefix(8))", isDirectory: true)
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    for git in gits where git.isStillPresent { kill(git.pid, SIGKILL) }
    for process in started where process.isRunning { kill(process.processIdentifier, SIGKILL) }
    for pipe in pipes { try? pipe.fileHandleForWriting.close() }
    if let scratch { try? FileManager.default.removeItem(at: scratch) }
  }

  // MARK: The click (`.wholeTree`)

  /// ⟲ review-mark4 P1, through the click's real path (`PaneRotationControl.endHook` → the seams → `AgentPaneProcesses.endHook`, `.wholeTree`, as the App's launcher),
  /// mutant "no git rule in the tree end": a hook shell whose `git` waits on a pipe, `sleep 60 | git cat-file --batch`. The end sends no signal at all: `git`, the shell and its
  /// `sleep` all run on, and the end reports the hook not ended, so the click tries again at its next look. Before, `git` died in 0.145 s.
  func testP1TheClicksEndNeverSignalsAHookWithGitInIt() async throws {
    let repo = scratch.appendingPathComponent("repo", isDirectory: true)
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    try runGit(["init", "-q"], in: repo)
    let hook = try startHook("/bin/sleep 60 | /usr/bin/git -C \"$0\" cat-file --batch", argument: repo.path)
    let git = try await waitForGit(under: hook.pid)
    let sleep = try XCTUnwrap(ProtectedOperationScan.snapshot(root: hook.pid).first { $0.name == "sleep" }, "no sleep under the hook")

    let harness = try RotationFakeCLIHarness()
    defer { harness.close() }
    let control = PaneRotationControl(seams: RotationFakeCLIHarness.Seams(harness: harness))
    let isEnded = await control.endHook(AgentProcessIdentity(pid: hook.pid, startMicroseconds: hook.startMicroseconds))

    XCTAssertFalse(isEnded, "a hook with a git in it reads as ended")
    XCTAssertTrue(git.isStillPresent, "the click's end killed git \(git.pid) under the hook")
    XCTAssertTrue(hook.isStillPresent, "the click's end signalled the hook while its git ran")
    XCTAssertEqual(kill(sleep.pid, 0), 0, "the click's end signalled the hook's sleep while its git ran")
    XCTAssertEqual(harness.hookEnds, [AgentProcessIdentity(pid: hook.pid, startMicroseconds: hook.startMicroseconds)])
  }

  /// ⟲ Mutant "the grace never looks for git": a hook that outlives SIGTERM (its trap does nothing) starts `git` once its `sleep` dies of the end's SIGTERM, inside the grace. The
  /// grace's next look finds it and stops every signal: no SIGTERM to the new `git`, and no SIGKILL sweep for the hook. Both run on, and the end reports the hook not ended.
  func testAGitTheHookStartsDuringTheGraceStopsEverySignal() async throws {
    let hook = try startHook("trap ':' TERM; /bin/sleep 30; /usr/bin/git hash-object --stdin")
    _ = try await waitForChild(named: "sleep", under: hook.pid)

    let processes = AgentPaneProcesses(grace: 1, refreshInterval: nil)
    let isEnded = await processes.end(process: AgentProcessIdentity(pid: hook.pid, startMicroseconds: hook.startMicroseconds), neverGit: .wholeTree)
    let git = try await waitForGit(under: hook.pid)

    XCTAssertFalse(isEnded, "the end swept a hook whose git started in the grace")
    XCTAssertTrue(git.isStillPresent, "the grace or the sweep killed the git the hook started")
    XCTAssertTrue(hook.isStillPresent, "the SIGKILL sweep ran while the hook's git lived")
  }

  /// ⟲ Mutant "the grace never looks for git": a hook whose SIGTERM trap runs `git` (a cleanup's `git stash`). The end's SIGTERM starts it; the grace's next look finds it, and
  /// nothing more is signalled. `git` runs to its own end.
  func testAGitTheHooksTermTrapRunsIsNeverSignalled() async throws {
    let hook = try startHook("trap '/usr/bin/git hash-object --stdin; exit 0' TERM; /bin/sleep 30 & wait")
    _ = try await waitForChild(named: "sleep", under: hook.pid)

    let processes = AgentPaneProcesses(grace: 1, refreshInterval: nil)
    let isEnded = await processes.end(process: AgentProcessIdentity(pid: hook.pid, startMicroseconds: hook.startMicroseconds), neverGit: .wholeTree)
    let git = try await waitForGit(under: hook.pid)

    XCTAssertFalse(isEnded, "the end swept a hook whose trap ran git")
    XCTAssertTrue(git.isStillPresent, "the end killed the git the hook's SIGTERM trap ran")
  }

  /// ⟲ headed-mark4 Q2 keeps: a hook with no `git` under it ends at the click at once, by SIGTERM, well within the grace.
  func testAHookWithNoGitEndsAtOnce() async throws {
    let hook = try startHook("/bin/sleep 60")
    let sleep = try await waitForChild(named: "sleep", under: hook.pid)

    let processes = AgentPaneProcesses(refreshInterval: nil)
    let begun = Date()
    let isEnded = await processes.end(process: AgentProcessIdentity(pid: hook.pid, startMicroseconds: hook.startMicroseconds), neverGit: .wholeTree)

    XCTAssertTrue(isEnded, "a hook with no git under it was left running")
    XCTAssertLessThan(Date().timeIntervalSince(begun), 2, "the end waited out its grace")
    let isSleepGone = await isGoneSoon(sleep)
    XCTAssertTrue(isSleepGone, "the hook's sleep outlived the end")
  }

  /// ⟲ lane-mark16 (headed-mark7 R4), mutant "the click's end reads ended for a hook that had ended": the done note names a hook Corc ended for the owner's click only when the
  /// end reached it while it ran. A running hook: SIGTERM, and true. The same hook once it has ended and been reaped (as Claude reaps its hooks): no signal, and false. Through
  /// the App's own end (`AgentPaneProcesses.endHook`).
  func testTheClicksEndReadsEndedOnlyForAHookThatStillRan() async throws {
    let hook = try startHook("/bin/sleep 60")
    let sleep = try await waitForChild(named: "sleep", under: hook.pid)
    let processes = AgentPaneProcesses(refreshInterval: nil)
    let identity = AgentProcessIdentity(pid: hook.pid, startMicroseconds: hook.startMicroseconds)

    let isEnded = await processes.endHook(process: identity)
    XCTAssertTrue(isEnded, "a running hook's end read as not ended")
    let isSleepGone = await isGoneSoon(sleep)
    XCTAssertTrue(isSleepGone, "the hook's sleep outlived the end")
    started.first { $0.processIdentifier == hook.pid }?.waitUntilExit()
    let again = await processes.endHook(process: identity)
    XCTAssertFalse(again, "the end of a hook that had already ended read as Corc's")
  }

  // MARK: Helpers

  /// The process is gone within `seconds` (10 ms steps). `isStillPresent` is true for a zombie, and a killed hook's child is reparented to launchd and stays one until launchd
  /// reaps it, so a look right after the end races that reap (the 23:14 gate failure, 0.095 s). A process that survives the end still fails: it never goes.
  private func isGoneSoon(_ process: ProcessStartIdentity, within seconds: TimeInterval = 2) async -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while process.isStillPresent {
      guard Date() < deadline else { return false }
      try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return true
  }

  /// A hook: `/bin/sh -c <command>`, its stdin a pipe this test holds open (a `git` reading it waits), `$0` = `argument`.
  private func startHook(_ command: String, argument: String = "sh") throws -> ProcessStartIdentity {
    let hook = Process()
    hook.executableURL = URL(fileURLWithPath: "/bin/sh")
    hook.arguments = ["-c", command, argument]
    hook.environment = ["PATH": "/usr/bin:/bin", "HOME": scratch.path]
    let input = Pipe()
    pipes.append(input)
    hook.standardInput = input
    hook.standardOutput = FileHandle.nullDevice
    hook.standardError = FileHandle.nullDevice
    try hook.run()
    started.append(hook)
    return try XCTUnwrap(ProcessStartIdentity.read(pid: hook.processIdentifier))
  }

  /// The `git` under `root`, within 5 s; kept for the tear-down.
  private func waitForGit(under root: Int32) async throws -> ProcessStartIdentity {
    let found = try await waitForChild(named: "git", under: root)
    gits.append(found)
    return found
  }

  private func waitForChild(named name: String, under root: Int32) async throws -> ProcessStartIdentity {
    var entry: ProcessSnapshotEntry?
    let deadline = Date().addingTimeInterval(5)
    while entry == nil, Date() < deadline {
      entry = ProtectedOperationScan.snapshot(root: root).first { $0.name == name }
      if entry == nil { try await Task.sleep(nanoseconds: 20_000_000) }
    }
    let found = try XCTUnwrap(entry, "no \(name) under \(root): \(ProtectedOperationScan.snapshot(root: root).map(\.name))")
    return try XCTUnwrap(ProcessStartIdentity.read(pid: found.pid))
  }

  private func runGit(_ arguments: [String], in folder: URL) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments = arguments
    process.currentDirectoryURL = folder
    process.environment = ["PATH": "/usr/bin:/bin", "HOME": scratch.path]
    try process.run()
    process.waitUntilExit()
    XCTAssertEqual(process.terminationStatus, 0, "git \(arguments.joined(separator: " "))")
  }
}
