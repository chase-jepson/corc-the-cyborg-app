import XCTest
import CommandOSShell
@testable import GitPanelCore

/// Integration tests: these run the REAL `git` binary against throwaway repos under the system
/// temp directory (cleaned up per test), rather than mocking Process. Per this project's testing
/// standard, execution correctness is proven by actually executing, not by reasoning about the
/// code — especially for the concurrent stdout/stderr drain, where a deadlock only shows up under
/// real I/O pressure.
final class GitCommandRunnerTests: XCTestCase {
  private var repoDirectories: [URL] = []

  override func tearDown() {
    for directory in repoDirectories {
      try? FileManager.default.removeItem(at: directory)
    }
    repoDirectories = []
    super.tearDown()
  }

  private func makeRepo(fileCount: Int = 0) throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("gitpanelcore-test-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    repoDirectories.append(directory)
    try Self.shell("git init -q -b main", in: directory)
    try Self.shell("git config user.email test@example.com", in: directory)
    try Self.shell("git config user.name Test", in: directory)
    for index in 0..<fileCount {
      try "content \(index)".write(to: directory.appendingPathComponent("file\(index).txt"), atomically: true, encoding: .utf8)
    }
    if fileCount > 0 {
      try Self.shell("git add -A", in: directory)
      try Self.shell("git commit -q -m base", in: directory)
    }
    return directory
  }

  /// Test-setup only (repo scaffolding, not the code under test) — the real `GitCommandRunner` is
  /// what every assertion below actually exercises. Still applies the SAME `GIT_*` strip as the
  /// runner: this helper also always targets an explicit `directory`, so it is equally vulnerable to
  /// an ambient `GIT_DIR` redirecting `git init`/`git commit` elsewhere — which is exactly how this
  /// suite corrupted a real branch the first time (this helper predated the fix and inherited the
  /// hook's environment unfiltered via `Process`'s default of inheriting the parent's environment).
  private static func shell(_ command: String, in directory: URL) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-c", command]
    process.currentDirectoryURL = directory
    process.environment = GitCommandRunner.strippingGitEnvironment(ProcessInfo.processInfo.environment)
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
  }

  private func testEnvironment() -> ProcessLaunchEnvironment {
    ProcessLaunchEnvironment(base: ProcessInfo.processInfo.environment)
  }

  // MARK: - Login environment

  /// ⟲ A run reads its environment on its own thread, never a shared pool's: at launch a read waits for
  /// the login shell (up to its 10 s deadline), and runs waiting on it must not stall other async work.
  /// More runs than the pool has threads start through each entry point (plain and cancellable) while
  /// the shell has not answered; a task started after them still runs at once.
  func testRunsWaitingForTheLoginEnvironmentDoNotStallOtherAsyncWork() throws {
    let resolver = GatedEnvironmentResolver(
      answer: GitCommandRunner.strippingGitEnvironment(ProcessInfo.processInfo.environment))
    defer { resolver.open() }  // never leave runs blocked after the test
    let runner = GitCommandRunner(launchEnvironment: ProcessLaunchEnvironment(resolver: resolver))
    let directory = FileManager.default.temporaryDirectory  // `git --version` reads no repository
    let runs = (ProcessInfo.processInfo.activeProcessorCount + 1) * 2
    let finished = DispatchSemaphore(value: 0)
    for index in 0..<runs {
      Task.detached {
        if index.isMultiple(of: 2) {
          _ = try? await runner.run(["--version"], in: directory, standardInput: nil)
        } else {
          _ = try? await runner.runCancellable(["--version"], in: directory)
        }
        finished.signal()
      }
    }
    let other = DispatchSemaphore(value: 0)

    Task.detached { other.signal() }

    XCTAssertEqual(other.wait(timeout: .now() + 3), .success, "runs waiting for the environment stalled the pool")
    resolver.open()
    // One deadline for all of them: a fresh 30 s per run would let hung runs hold the test ~19 min.
    let deadline = DispatchTime.now() + 30
    let finishedInTime = (0..<runs).prefix(while: { _ in finished.wait(timeout: deadline) == .success }).count
    XCTAssertEqual(finishedInTime, runs, "a run never finished")
  }

  // MARK: - Cancellation

  /// The longest a cancelled run may take to return: git and its children get SIGTERM at once.
  private static let cancelBudget: TimeInterval = 5

  /// A git alias whose shell sleeps (git itself stops an alias's child when it is signalled).
  private static func slowAlias(seconds: String) -> [String] {
    ["-c", "alias.slow=!sleep \(seconds)", "slow"]
  }

  /// A pre-commit hook that sleeps for a unique duration, so `pgrep` finds exactly this test's hook.
  /// Unlike an alias's child, git does NOT stop a running hook when git is signalled.
  private func installSleepingPreCommitHook(in repo: URL, seconds: String) throws {
    try installPreCommitHook(in: repo, body: "sleep \(seconds)\n")
  }

  private func installPreCommitHook(in repo: URL, body: String) throws {
    let hooks = repo.appendingPathComponent(".git/hooks")
    let hook = hooks.appendingPathComponent("pre-commit")
    try ("#!/bin/sh\n" + body).write(to: hook, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
    // Absolute hooksPath: a global core.hooksPath on this machine would otherwise bypass .git/hooks.
    try Self.shell("git config core.hooksPath '\(hooks.path)'", in: repo)
  }

  private static func isProcessRunning(matching pattern: String) throws -> Bool {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
    process.arguments = ["-f", pattern]
    process.standardOutput = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    return process.terminationStatus == 0
  }

  /// §3c R3: a hung hook must not hold the worktree lock forever. The hook git started must stop
  /// too — it outlives git otherwise, and holds git's pipes open.
  /// ⟲ H2: an argument list past the limit throws a Swift error before `Process.run()` — which
  /// would otherwise raise an uncatchable Objective-C exception and abort the app.
  func testTooManyArgumentsThrowsInsteadOfLaunching() async throws {
    let runner: any GitCommandRunning = GitCommandRunner(launchEnvironment: testEnvironment())
    let arguments = ["rev-list"] + Array(repeating: "HEAD", count: 4200)
    do {
      _ = try await runner.run(arguments, in: FileManager.default.temporaryDirectory)
      XCTFail("expected GitTooManyArguments")
    } catch {
      XCTAssertEqual(error as? GitTooManyArguments, GitTooManyArguments(count: arguments.count))
    }
    do {
      _ = try await runner.runCancellable(arguments, in: FileManager.default.temporaryDirectory)
      XCTFail("expected GitTooManyArguments")
    } catch {
      XCTAssertEqual(error as? GitTooManyArguments, GitTooManyArguments(count: arguments.count))
    }
  }

  func testCancellableRunPipesStandardInput() async throws {
    let runner: any GitCommandRunning = GitCommandRunner(launchEnvironment: testEnvironment())
    let result = try await runner.runCancellable(
      ["hash-object", "--stdin"], in: FileManager.default.temporaryDirectory, standardInput: Data("hello\n".utf8))
    XCTAssertEqual(String(decoding: result.standardOutput, as: UTF8.self), "ce013625030ba8dba906f756967f9e9ca394464a\n")
  }

  func testCancellingACancellableRunStopsGitAndItsHook() async throws {
    let repo = try makeRepo()
    let seconds = "37.\(Int.random(in: 100...999))"
    try installSleepingPreCommitHook(in: repo, seconds: seconds)
    // Through the protocol, as WorktreeCreator calls it: the real runner's version must be reached.
    let runner: any GitCommandRunning = GitCommandRunner(launchEnvironment: testEnvironment())
    let task = Task { try await runner.runCancellable(["commit", "--allow-empty", "-q", "-m", "x"], in: repo) }
    try await Task.sleep(for: .milliseconds(700))
    XCTAssertTrue(try Self.isProcessRunning(matching: "sleep \(seconds)"), "the hook should be running")

    let cancelledAt = Date()
    task.cancel()
    do {
      _ = try await task.value
      XCTFail("a cancelled run must throw")
    } catch is CancellationError {
    }
    XCTAssertLessThan(Date().timeIntervalSince(cancelledAt), Self.cancelBudget)
    try await Task.sleep(for: .milliseconds(300))
    XCTAssertFalse(try Self.isProcessRunning(matching: "sleep \(seconds)"), "the hook must be stopped too")
  }

  /// Review M1: a hook that backgrounds a child (`sleep … &`) leaves git's pipes open after git
  /// exits. The run must end shortly after git does — not when that orphan finally exits — and keep
  /// git's own result.
  func testRunEndsSoonAfterGitExitsEvenWhenAHookChildHoldsItsPipes() async throws {
    let repo = try makeRepo()
    let seconds = "9.\(Int.random(in: 100...999))"
    try installPreCommitHook(in: repo, body: "echo from-hook >&2\nsleep \(seconds) &\n")
    let runner = GitCommandRunner(launchEnvironment: testEnvironment())
    let startedAt = Date()
    let result = try await runner.run(["commit", "--allow-empty", "-q", "-m", "x"], in: repo)
    XCTAssertTrue(result.succeeded)
    XCTAssertTrue(result.standardError.contains("from-hook"), "output read before git exited is kept")
    XCTAssertLessThan(Date().timeIntervalSince(startedAt), Self.cancelBudget)
  }

  // MARK: - Stray processes holding git's pipes (review M-B)

  /// More concurrent orphan-holding runs than GCD's worker-thread limit would survive.
  private static let orphanRunCount = 80
  private static let largeOutputBytes = 5 * 1_024 * 1_024

  private static func openDescriptorCount() -> Int {
    (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count) ?? -1
  }

  /// Runs `orphanRunCount` git aliases at once, each leaving a `sleep` holding git's pipes.
  private func runManyOrphanHoldingCommands(in repo: URL, runner: GitCommandRunner) async throws {
    let alias = ["-c", "alias.orphan=!sleep 25 &", "orphan"]
    try await withThrowingTaskGroup(of: Void.self) { group in
      for _ in 0..<Self.orphanRunCount {
        group.addTask { _ = try await runner.run(alias, in: repo) }
      }
      try await group.waitForAll()
    }
  }

  func testRunsAfterManyOrphanHoldingRunsStillReturnGitsOutput() async throws {
    let repo = try makeRepo(fileCount: 1)
    let runner = GitCommandRunner(launchEnvironment: testEnvironment())
    let expected = try await runner.run(["rev-parse", "HEAD"], in: repo).standardOutput
    XCTAssertEqual(expected.count, 41, "a full SHA and a newline")

    try await runManyOrphanHoldingCommands(in: repo, runner: runner)

    let after = try await runner.run(["rev-parse", "HEAD"], in: repo)
    XCTAssertEqual(after.standardOutput, expected)
  }

  func testOrphanHoldingRunsLeaveNoOpenDescriptorsBehind() async throws {
    let repo = try makeRepo(fileCount: 1)
    let runner = GitCommandRunner(launchEnvironment: testEnvironment())
    _ = try await runner.run(["rev-parse", "HEAD"], in: repo)
    let baseline = Self.openDescriptorCount()

    try await runManyOrphanHoldingCommands(in: repo, runner: runner)

    XCTAssertLessThanOrEqual(Self.openDescriptorCount(), baseline + 4, "read ends must be closed")
  }

  private func makeLargeFile(in repo: URL) throws -> Data {
    var bytes = [UInt8](repeating: 0, count: Self.largeOutputBytes)
    for index in bytes.indices { bytes[index] = UInt8(truncatingIfNeeded: index &* 31 &+ index >> 11) }
    let data = Data(bytes)
    try data.write(to: repo.appendingPathComponent("large.bin"))
    return data
  }

  func testLargeOutputIsByteComplete() async throws {
    let repo = try makeRepo()
    let data = try makeLargeFile(in: repo)
    let runner = GitCommandRunner(launchEnvironment: testEnvironment())
    let result = try await runner.run(["-c", "alias.big=!cat large.bin", "big"], in: repo)
    XCTAssertEqual(result.standardOutput, data)
  }

  func testLargeOutputIsByteCompleteWhileAStrayChildHoldsThePipe() async throws {
    let repo = try makeRepo()
    let data = try makeLargeFile(in: repo)
    let runner = GitCommandRunner(launchEnvironment: testEnvironment())
    let startedAt = Date()
    let result = try await runner.run(["-c", "alias.big=!sleep 25 & cat large.bin", "big"], in: repo)
    XCTAssertEqual(result.standardOutput, data)
    XCTAssertLessThan(Date().timeIntervalSince(startedAt), Self.cancelBudget)
  }

  /// Waiting for git's exit must not add run-loop latency to every call (it once added ~65 ms each).
  func testQuickGitCallsStayQuick() async throws {
    let repo = try makeRepo(fileCount: 1)
    let runner = GitCommandRunner(launchEnvironment: testEnvironment())
    let startedAt = Date()
    for _ in 0..<20 {
      _ = try await runner.run(["rev-parse", "HEAD"], in: repo)
    }
    XCTAssertLessThan(Date().timeIntervalSince(startedAt), 0.8, "20 quick git calls")
  }

  /// Review L1: once git is reaped its pid can belong to anything; a late cancel must not signal it.
  func testLateCancelAfterGitExitedSignalsNothing() throws {
    let stranger = Process()
    stranger.executableURL = URL(fileURLWithPath: "/bin/sleep")
    stranger.arguments = ["5"]
    try stranger.run()
    defer { stranger.terminate() }

    let cancellation = GitRunCancellation()
    cancellation.started(stranger.processIdentifier)
    cancellation.exited()
    cancellation.cancel()
    Thread.sleep(forTimeInterval: 0.2)
    XCTAssertTrue(stranger.isRunning, "a pid recorded for a reaped git must never be signalled")
  }

  /// Final review M1: the termination handler can run before `started` records the pid (git exits
  /// at once). A pid recorded after the reap must not be signalled either.
  func testPidRecordedAfterTheReapIsNeverSignalled() throws {
    let stranger = Process()
    stranger.executableURL = URL(fileURLWithPath: "/bin/sleep")
    stranger.arguments = ["5"]
    try stranger.run()
    defer { stranger.terminate() }

    let cancellation = GitRunCancellation()
    cancellation.exited()
    cancellation.started(stranger.processIdentifier)
    cancellation.cancel()
    Thread.sleep(forTimeInterval: 0.2)
    XCTAssertTrue(stranger.isRunning)
  }

  /// The same when the cancel came first, while git was starting.
  func testACancelBeforeAReapedPidSignalsNothing() throws {
    let stranger = Process()
    stranger.executableURL = URL(fileURLWithPath: "/bin/sleep")
    stranger.arguments = ["5"]
    try stranger.run()
    defer { stranger.terminate() }

    let cancellation = GitRunCancellation()
    cancellation.starting()
    cancellation.cancel()
    cancellation.exited()
    cancellation.started(stranger.processIdentifier)
    Thread.sleep(forTimeInterval: 0.2)
    XCTAssertTrue(stranger.isRunning)
  }

  /// A cancel while git is starting still ends a process that ignores SIGTERM.
  func testACancelDuringTheStartEscalatesToKill() throws {
    let stubborn = Process()
    stubborn.executableURL = URL(fileURLWithPath: "/bin/sh")
    let ready = "/private/tmp/commandos-git-ready-\(UUID().uuidString)"
    defer { try? FileManager.default.removeItem(atPath: ready) }
    stubborn.arguments = ["-c", "trap '' TERM; : > '\(ready)'; exec sleep 15"]
    try stubborn.run()
    defer { if stubborn.isRunning { kill(stubborn.processIdentifier, SIGKILL) } }
    let readyDeadline = Date().addingTimeInterval(10)
    while !FileManager.default.fileExists(atPath: ready), Date() < readyDeadline { usleep(5_000) }
    XCTAssertTrue(FileManager.default.fileExists(atPath: ready), "timed out waiting for the child to ignore SIGTERM")

    let cancellation = GitRunCancellation(killGrace: 0.3)
    cancellation.starting()
    cancellation.cancel()
    cancellation.started(stubborn.processIdentifier)
    stubborn.waitUntilExit()
    XCTAssertEqual(stubborn.terminationReason, .uncaughtSignal)
    XCTAssertEqual(stubborn.terminationStatus, SIGKILL)
  }

  /// Final review L5: a process that ignores SIGTERM gets SIGKILL after the kill grace.
  ///
  /// `exec`: ONE process that only SIGKILL can end (an ignored signal stays ignored across exec). With
  /// a forked `sleep`, the escalation killed the child first and a loaded `sh` could reap it and exit
  /// 137 before its own SIGKILL landed — the gate failed twice on that race.
  func testCancelEscalatesToKillWhenTermIsIgnored() throws {
    let stubborn = Process()
    stubborn.executableURL = URL(fileURLWithPath: "/bin/sh")
    // The script marks itself ready after `trap`; the test signals only then (not after a fixed sleep).
    let ready = "/private/tmp/commandos-git-ready-\(UUID().uuidString)"
    defer { try? FileManager.default.removeItem(atPath: ready) }
    stubborn.arguments = ["-c", "trap '' TERM; : > '\(ready)'; exec sleep 30"]
    try stubborn.run()
    defer { if stubborn.isRunning { kill(stubborn.processIdentifier, SIGKILL) } }
    let readyDeadline = Date().addingTimeInterval(10)
    while !FileManager.default.fileExists(atPath: ready), Date() < readyDeadline { usleep(5_000) }
    XCTAssertTrue(FileManager.default.fileExists(atPath: ready), "timed out waiting for the child to ignore SIGTERM")

    let cancellation = GitRunCancellation(killGrace: 0.3)
    cancellation.started(stubborn.processIdentifier)
    cancellation.cancel()
    Thread.sleep(forTimeInterval: 0.2)
    XCTAssertTrue(stubborn.isRunning, "SIGTERM is ignored")
    stubborn.waitUntilExit()
    XCTAssertEqual(stubborn.terminationReason, .uncaughtSignal)
    XCTAssertEqual(stubborn.terminationStatus, SIGKILL)
  }

  // MARK: - Standard input (final review L1) and output after exit (L2)

  private static let oneMegabyte = 1_024 * 1_024

  private static func patternedData(count: Int) -> Data {
    Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ $0 >> 9) })
  }

  func testLargeStandardInputRoundTripsWithoutHanging() async throws {
    let repo = try makeRepo()
    let input = Self.patternedData(count: Self.oneMegabyte)
    let runner = GitCommandRunner(launchEnvironment: testEnvironment())
    let startedAt = Date()
    let result = try await runner.run(["-c", "alias.e=!cat", "e"], in: repo, standardInput: input)
    XCTAssertEqual(result.standardOutput, input)
    XCTAssertLessThan(Date().timeIntervalSince(startedAt), Self.cancelBudget)
  }

  func testStandardInputToAGitThatExitsWithoutReadingItIsAnErrorNotACrash() async throws {
    let repo = try makeRepo(fileCount: 1)
    let runner = GitCommandRunner(launchEnvironment: testEnvironment())
    do {
      _ = try await runner.run(["rev-parse", "HEAD"], in: repo, standardInput: Self.patternedData(count: Self.oneMegabyte))
      XCTFail("unread input must be reported")
    } catch let failure as GitProcessFailure {
      XCTAssertTrue(failure.standardError.contains("didn't read all of its input"), failure.standardError)
    }
  }

  /// A stray child that keeps writing after git exits is read only up to the cap.
  func testOutputAfterGitExitsIsCapped() async throws {
    let repo = try makeRepo()
    _ = try makeLargeFile(in: repo)
    let runner = GitCommandRunner(launchEnvironment: testEnvironment())
    let startedAt = Date()
    let result = try await runner.run(["-c", "alias.late=!(sleep 0.3; cat large.bin) &", "late"], in: repo)
    XCTAssertLessThanOrEqual(result.standardOutput.count, GitOutputCollector.maxBytesAfterExit)
    XCTAssertLessThan(Date().timeIntervalSince(startedAt), Self.cancelBudget)
  }

  func testPlainRunLetsGitFinishWhenTheTaskIsCancelled() async throws {
    let repo = try makeRepo()
    let runner = GitCommandRunner(launchEnvironment: testEnvironment())
    let task = Task { try await runner.run(Self.slowAlias(seconds: "0.5"), in: repo) }
    task.cancel()
    let result = try await task.value
    XCTAssertTrue(result.succeeded)
  }

  func testStatusOnCleanRepoReturnsNoEntries() async throws {
    let repo = try makeRepo(fileCount: 1)
    let runner = GitCommandRunner(launchEnvironment: testEnvironment())
    let result = try await runner.run(GitCommand.status(), in: repo)
    let snapshot = GitStatusParser.parse(result.standardOutput)
    XCTAssertEqual(snapshot.branch.headName, "main")
    XCTAssertTrue(snapshot.entries.isEmpty)
  }

  /// ⟲ lane-mark12 item 10 (headed-mark3 N1 and N3: "Git is busy in this folder." for a second, with no git under the agent's CLI), mutant "no --no-optional-locks": Corc's own
  /// panel refresh never takes the folder's index lock, so a rotation's tick never reads it as the folder's git. A tracked file whose stat data went stale makes a plain `git status`
  /// take `index.lock` and write the index again (a new file in place: a new inode, the control below). Corc's status and the worktree check leave it as it was.
  func testCorcsOwnStatusTakesNoIndexLock() async throws {
    let repo = try makeRepo(fileCount: 1)
    let runner = GitCommandRunner(launchEnvironment: testEnvironment())
    let index = repo.appendingPathComponent(".git/index").path
    func inode() throws -> Int { try XCTUnwrap(FileManager.default.attributesOfItem(atPath: index)[.systemFileNumber] as? Int) }
    func staleStat() throws {
      try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-3_600)], ofItemAtPath: repo.appendingPathComponent("file0.txt").path)
    }
    try staleStat()
    let before = try inode()

    _ = try await runner.run(GitCommand.status(), in: repo)
    _ = try await runner.run(GitCommand.ignoredAwareStatus(), in: repo)

    XCTAssertEqual(try inode(), before, "Corc's own git wrote the index again, so it took index.lock")
    _ = try await runner.run(["status", "--porcelain=v2"], in: repo)
    XCTAssertNotEqual(try inode(), before, "a plain status left the index alone: the check above proves nothing")
  }

  func testStageCommitRoundTripEndsClean() async throws {
    let repo = try makeRepo(fileCount: 0)
    let runner = GitCommandRunner(launchEnvironment: testEnvironment())

    try "hello".write(to: repo.appendingPathComponent("new.txt"), atomically: true, encoding: .utf8)
    let beforeStage = GitStatusParser.parse(try await runner.run(GitCommand.status(), in: repo).standardOutput)
    XCTAssertEqual(beforeStage.entries, [.untracked(path: "new.txt")])

    _ = try await runner.run(GitCommand.stage(["new.txt"]), in: repo)
    let afterStage = GitStatusParser.parse(try await runner.run(GitCommand.status(), in: repo).standardOutput)
    guard case let .tracked(change)? = afterStage.entries.first else { return XCTFail("expected a staged entry") }
    XCTAssertTrue(change.isStaged)

    _ = try await runner.run(GitCommand.commit(), in: repo, standardInput: Data("test commit".utf8))
    let afterCommit = GitStatusParser.parse(try await runner.run(GitCommand.status(), in: repo).standardOutput)
    XCTAssertTrue(afterCommit.entries.isEmpty)
  }

  func testUnstageReturnsFileToUntracked() async throws {
    let repo = try makeRepo(fileCount: 0)
    let runner = GitCommandRunner(launchEnvironment: testEnvironment())
    try "hello".write(to: repo.appendingPathComponent("new.txt"), atomically: true, encoding: .utf8)
    _ = try await runner.run(GitCommand.stage(["new.txt"]), in: repo)
    _ = try await runner.run(GitCommand.unstage(["new.txt"]), in: repo)
    let snapshot = GitStatusParser.parse(try await runner.run(GitCommand.status(), in: repo).standardOutput)
    XCTAssertEqual(snapshot.entries, [.untracked(path: "new.txt")])
  }

  func testPushToLocalBareRemoteSucceeds() async throws {
    let bareRemote = FileManager.default.temporaryDirectory.appendingPathComponent("gitpanelcore-bare-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: bareRemote, withIntermediateDirectories: true)
    repoDirectories.append(bareRemote)
    try Self.shell("git init -q --bare -b main", in: bareRemote)

    let repo = try makeRepo(fileCount: 1)
    try Self.shell("git remote add origin \(bareRemote.path)", in: repo)

    let runner = GitCommandRunner(launchEnvironment: testEnvironment())
    let result = try await runner.run(GitCommand.push(setUpstream: true), in: repo)
    XCTAssertTrue(result.succeeded)
  }

  func testNonZeroExitThrowsWithStderrSurfaced() async throws {
    let repo = try makeRepo(fileCount: 1)
    let runner = GitCommandRunner(launchEnvironment: testEnvironment())
    do {
      _ = try await runner.run(["show", "not-a-real-ref"], in: repo)
      XCTFail("expected GitProcessFailure")
    } catch let failure as GitProcessFailure {
      XCTAssertNotEqual(failure.exitStatus, 0)
      XCTAssertFalse(failure.standardError.isEmpty)
      XCTAssertEqual(failure.errorDescription, failure.standardError.trimmingCharacters(in: .whitespacesAndNewlines))
    }
  }

  func testStrippingGitEnvironmentRemovesOnlyGitPrefixedKeys() {
    let input = [
      "PATH": "/usr/bin", "HOME": "/private/tmp/home",
      "GIT_DIR": "/somewhere/.git", "GIT_WORK_TREE": "/somewhere",
      "GIT_INDEX_FILE": "/somewhere/.git/index", "GIT_AUTHOR_NAME": "x",
    ]
    XCTAssertEqual(GitCommandRunner.strippingGitEnvironment(input), ["PATH": "/usr/bin", "HOME": "/private/tmp/home"])
  }

  /// Regression test for a real incident: this package's own integration tests, run from inside a
  /// pre-push hook (which git populates with GIT_DIR/GIT_WORK_TREE pointing at the REAL repo being
  /// pushed), inherited those vars via `ProcessInfo.processInfo.environment` and committed throwaway
  /// fixtures onto the real branch — because an ambient GIT_DIR overrides git's normal cwd-based
  /// repo discovery. This sets the exact same hostile vars a hook would and proves the runner's git
  /// still resolves `repo` (the directory `run` was scoped to), not the bogus GIT_DIR path. The bogus
  /// path deliberately points nowhere real: even if the strip regressed, the worst case is `git`
  /// failing with "not a git repository", never touching an actual repository.
  func testStripsAmbientGitDirSoRunnerOperatesOnRequestedRepoNotHookEnv() async throws {
    let repo = try makeRepo(fileCount: 1)
    let bogusGitDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("gitpanelcore-bogus-\(UUID().uuidString)/.git").path
    let hostileEnvironment = ProcessLaunchEnvironment(
      base: ProcessInfo.processInfo.environment.merging(
        ["GIT_DIR": bogusGitDir, "GIT_WORK_TREE": (bogusGitDir as NSString).deletingLastPathComponent]
      ) { _, hostile in hostile })
    let runner = GitCommandRunner(launchEnvironment: hostileEnvironment)

    let result = try await runner.run(GitCommand.status(), in: repo)
    let snapshot = GitStatusParser.parse(result.standardOutput)
    XCTAssertEqual(snapshot.branch.headName, "main")
    XCTAssertTrue(snapshot.entries.isEmpty)
    XCTAssertFalse(FileManager.default.fileExists(atPath: bogusGitDir), "must never have touched the bogus path")
  }

  /// Real (not synthetic-worst-case) proof that draining stdout/stderr concurrently handles a
  /// payload well past a single pipe buffer (64KB on macOS) without truncation or hanging — status
  /// output listing thousands of untracked files.
  func testLargeStatusOutputIsFullyReadWithoutTruncationOrHang() async throws {
    let repo = try makeRepo(fileCount: 0)
    let fileCount = 4000
    for index in 0..<fileCount {
      try "content \(index)".write(to: repo.appendingPathComponent("untracked\(index).txt"), atomically: true, encoding: .utf8)
    }
    let runner = GitCommandRunner(launchEnvironment: testEnvironment())
    let result = try await runner.run(GitCommand.status(), in: repo)
    XCTAssertGreaterThan(result.standardOutput.count, 64 * 1024)
    let snapshot = GitStatusParser.parse(result.standardOutput)
    XCTAssertEqual(snapshot.entries.count, fileCount)
  }

  // MARK: - Branches

  func testBranchListReflectsCurrentAndOtherLocalBranches() async throws {
    let repo = try makeRepo(fileCount: 1)
    try Self.shell("git switch -c feature/x -q", in: repo)
    try Self.shell("git switch main -q", in: repo)
    let runner = GitCommandRunner(launchEnvironment: testEnvironment())

    let result = try await runner.run(GitCommand.branchList(), in: repo)
    let text = String(data: result.standardOutput, encoding: .utf8) ?? ""
    let branches = GitBranchListParser.parse(text)

    XCTAssertEqual(Set(branches.map(\.name)), Set(["main", "feature/x"]))
    XCTAssertEqual(branches.first(where: { $0.name == "main" })?.isCurrent, true)
    XCTAssertEqual(branches.first(where: { $0.name == "feature/x" })?.isCurrent, false)
  }

  func testSwitchBranchMovesCurrentBranch() async throws {
    let repo = try makeRepo(fileCount: 1)
    try Self.shell("git branch feature/x", in: repo)
    let runner = GitCommandRunner(launchEnvironment: testEnvironment())

    _ = try await runner.run(GitCommand.switchBranch("feature/x"), in: repo)
    let status = GitStatusParser.parse(try await runner.run(GitCommand.status(), in: repo).standardOutput)
    XCTAssertEqual(status.branch.headName, "feature/x")
  }

  func testCreateBranchSwitchesToNewBranch() async throws {
    let repo = try makeRepo(fileCount: 1)
    let runner = GitCommandRunner(launchEnvironment: testEnvironment())

    _ = try await runner.run(GitCommand.createBranch("feature/y"), in: repo)
    let status = GitStatusParser.parse(try await runner.run(GitCommand.status(), in: repo).standardOutput)
    XCTAssertEqual(status.branch.headName, "feature/y")
  }

  // MARK: - Fetch / pull

  func testFetchFromLocalBareRemoteSucceeds() async throws {
    let (repo, _) = try makeRepoWithBareRemote()
    let runner = GitCommandRunner(launchEnvironment: testEnvironment())
    let result = try await runner.run(GitCommand.fetch(), in: repo)
    XCTAssertTrue(result.succeeded)
  }

  func testPullFastForwardsWhenRemoteHasNewCommits() async throws {
    let (repo, bareRemote) = try makeRepoWithBareRemote()
    let runner = GitCommandRunner(launchEnvironment: testEnvironment())
    _ = try await runner.run(GitCommand.push(setUpstream: true), in: repo)

    // A second clone pushes a new commit to the shared bare remote.
    let otherClone = FileManager.default.temporaryDirectory.appendingPathComponent("gitpanelcore-clone-\(UUID().uuidString)")
    repoDirectories.append(otherClone)
    try Self.shell("git clone -q \(bareRemote.path) \(otherClone.path)", in: FileManager.default.temporaryDirectory)
    try Self.shell("git config user.email test@example.com", in: otherClone)
    try Self.shell("git config user.name Test", in: otherClone)
    try "new content".write(to: otherClone.appendingPathComponent("new.txt"), atomically: true, encoding: .utf8)
    try Self.shell("git add -A && git commit -q -m upstream-change", in: otherClone)
    try Self.shell("git push -q", in: otherClone)

    _ = try await runner.run(GitCommand.fetch(), in: repo)
    let result = try await runner.run(GitCommand.pull(), in: repo)
    XCTAssertTrue(result.succeeded)
    XCTAssertTrue(FileManager.default.fileExists(atPath: repo.appendingPathComponent("new.txt").path))
  }

  private func makeRepoWithBareRemote() throws -> (repo: URL, bareRemote: URL) {
    let bareRemote = FileManager.default.temporaryDirectory.appendingPathComponent("gitpanelcore-bare-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: bareRemote, withIntermediateDirectories: true)
    repoDirectories.append(bareRemote)
    try Self.shell("git init -q --bare -b main", in: bareRemote)

    let repo = try makeRepo(fileCount: 1)
    try Self.shell("git remote add origin \(bareRemote.path)", in: repo)
    return (repo, bareRemote)
  }

  // MARK: - Log

  func testLogReturnsCommitsMostRecentFirst() async throws {
    let repo = try makeRepo(fileCount: 0)
    let runner = GitCommandRunner(launchEnvironment: testEnvironment())
    try "one".write(to: repo.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
    try Self.shell("git add -A && git commit -q -m first", in: repo)
    try "two".write(to: repo.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
    try Self.shell("git add -A && git commit -q -m second", in: repo)

    let result = try await runner.run(GitCommand.log(), in: repo)
    let entries = GitLogParser.parse(result.standardOutput)
    XCTAssertEqual(entries.map(\.subject), ["second", "first"])
    XCTAssertEqual(entries.map(\.author), ["Test", "Test"])
  }

  // MARK: - Stash

  func testStashPushListAndPopRoundTrip() async throws {
    let repo = try makeRepo(fileCount: 1)
    let runner = GitCommandRunner(launchEnvironment: testEnvironment())
    try "edited".write(to: repo.appendingPathComponent("file0.txt"), atomically: true, encoding: .utf8)

    _ = try await runner.run(GitCommand.stashPush(message: "wip"), in: repo)
    let cleanAfterStash = GitStatusParser.parse(try await runner.run(GitCommand.status(), in: repo).standardOutput)
    XCTAssertTrue(cleanAfterStash.entries.isEmpty)

    let listResult = try await runner.run(GitCommand.stashList(), in: repo)
    let stashes = GitStashParser.parse(listResult.standardOutput)
    XCTAssertEqual(stashes.count, 1)
    XCTAssertTrue(stashes[0].subject.contains("wip"))

    _ = try await runner.run(GitCommand.stashPop(), in: repo)
    let afterPop = GitStatusParser.parse(try await runner.run(GitCommand.status(), in: repo).standardOutput)
    guard case let .tracked(change)? = afterPop.entries.first else { return XCTFail("expected the edit to return") }
    XCTAssertEqual(change.path, "file0.txt")
    XCTAssertTrue(change.hasUnstagedChanges)

    let emptyListResult = try await runner.run(GitCommand.stashList(), in: repo)
    XCTAssertTrue(GitStashParser.parse(emptyListResult.standardOutput).isEmpty)
  }

  func testStashApplyKeepsTheStashEntry() async throws {
    let repo = try makeRepo(fileCount: 1)
    let runner = GitCommandRunner(launchEnvironment: testEnvironment())
    try "edited".write(to: repo.appendingPathComponent("file0.txt"), atomically: true, encoding: .utf8)
    _ = try await runner.run(GitCommand.stashPush(), in: repo)

    _ = try await runner.run(GitCommand.stashApply(), in: repo)
    let afterApply = GitStatusParser.parse(try await runner.run(GitCommand.status(), in: repo).standardOutput)
    XCTAssertFalse(afterApply.entries.isEmpty)

    let stashes = GitStashParser.parse(try await runner.run(GitCommand.stashList(), in: repo).standardOutput)
    XCTAssertEqual(stashes.count, 1, "apply must not drop the stash entry the way pop does")
  }

  // MARK: - Discard

  func testDiscardChangesRevertsWorktreeToIndex() async throws {
    let repo = try makeRepo(fileCount: 1)
    let runner = GitCommandRunner(launchEnvironment: testEnvironment())
    let fileURL = repo.appendingPathComponent("file0.txt")
    try "hacked content".write(to: fileURL, atomically: true, encoding: .utf8)

    let beforeDiscard = GitStatusParser.parse(try await runner.run(GitCommand.status(), in: repo).standardOutput)
    XCTAssertFalse(beforeDiscard.entries.isEmpty)

    _ = try await runner.run(GitCommand.discardChanges(["file0.txt"]), in: repo)

    let afterDiscard = GitStatusParser.parse(try await runner.run(GitCommand.status(), in: repo).standardOutput)
    XCTAssertTrue(afterDiscard.entries.isEmpty)
    XCTAssertEqual(try String(contentsOf: fileURL, encoding: .utf8), "content 0")
  }

  func testDiscardChangesLeavesStagedContentUntouched() async throws {
    let repo = try makeRepo(fileCount: 1)
    let runner = GitCommandRunner(launchEnvironment: testEnvironment())
    let fileURL = repo.appendingPathComponent("file0.txt")
    try "staged edit".write(to: fileURL, atomically: true, encoding: .utf8)
    _ = try await runner.run(GitCommand.stage(["file0.txt"]), in: repo)
    try "further unstaged edit".write(to: fileURL, atomically: true, encoding: .utf8)

    _ = try await runner.run(GitCommand.discardChanges(["file0.txt"]), in: repo)

    let afterDiscard = GitStatusParser.parse(try await runner.run(GitCommand.status(), in: repo).standardOutput)
    guard case let .tracked(change)? = afterDiscard.entries.first else { return XCTFail("expected the staged change to remain") }
    XCTAssertTrue(change.isStaged)
    XCTAssertFalse(change.hasUnstagedChanges, "restore must have reverted the worktree back to the staged content")
  }

  // MARK: - Worktrees

  func testWorktreeAddListAndRemoveRoundTripOnRealGit() async throws {
    let repo = try makeRepo(fileCount: 1)
    let runner = GitCommandRunner(launchEnvironment: testEnvironment())
    let head = try await Self.output(of: GitCommand.verifyCommit("HEAD"), in: repo, runner: runner)
    let worktreePath = repo.path + ".worktrees/with space"
    repoDirectories.append(URL(fileURLWithPath: repo.path + ".worktrees"))

    _ = try await runner.run(GitCommand.createBranchRef("cos/x", at: head), in: repo)
    _ = try await runner.run(GitCommand.worktreeAdd(path: worktreePath, branch: "cos/x"), in: repo)
    let listed = GitWorktreeListParser.parse(try await runner.run(GitCommand.worktreeList(), in: repo).standardOutput)
    XCTAssertEqual(listed.count, 2)
    XCTAssertEqual(listed.last?.branch, "cos/x")
    XCTAssertEqual(listed.last?.head, head)
    XCTAssertTrue(listed.last?.path.hasSuffix(".worktrees/with space") ?? false)
    _ = try await runner.run(GitCommand.branchExists("cos/x"), in: repo)

    _ = try await runner.run(GitCommand.worktreeRemove(path: worktreePath), in: repo)
    _ = try await runner.run(GitCommand.deleteBranch("cos/x", ifAt: head), in: repo)
    let afterRemove = GitWorktreeListParser.parse(try await runner.run(GitCommand.worktreeList(), in: repo).standardOutput)
    XCTAssertEqual(afterRemove.count, 1)
    XCTAssertFalse(FileManager.default.fileExists(atPath: worktreePath))
    do {
      _ = try await runner.run(GitCommand.branchExists("cos/x"), in: repo)
      XCTFail("branch should be gone")
    } catch is GitProcessFailure {}
  }

  func testDeleteBranchRefusesWhenTipMovedFromExpected() async throws {
    let repo = try makeRepo(fileCount: 1)
    let runner = GitCommandRunner(launchEnvironment: testEnvironment())
    let staleTip = try await Self.output(of: GitCommand.verifyCommit("HEAD"), in: repo, runner: runner)
    try Self.shell("git branch cos/x && git switch -q cos/x && git commit -q --allow-empty -m moved && git switch -q main", in: repo)

    do {
      _ = try await runner.run(GitCommand.deleteBranch("cos/x", ifAt: staleTip), in: repo)
      XCTFail("compare-and-delete must refuse a branch whose tip moved")
    } catch is GitProcessFailure {}
    _ = try await runner.run(GitCommand.branchExists("cos/x"), in: repo)
  }

  func testCheckRefFormatRejectsLockSuffix() async throws {
    let repo = try makeRepo(fileCount: 1)
    let runner = GitCommandRunner(launchEnvironment: testEnvironment())
    _ = try await runner.run(GitCommand.checkRefFormat(branch: "cos/ok-name"), in: repo)
    do {
      _ = try await runner.run(GitCommand.checkRefFormat(branch: "cos/bad.lock"), in: repo)
      XCTFail("expected check-ref-format to reject a .lock suffix")
    } catch is GitProcessFailure {}
  }

  func testCreateBranchRefRefusesAnExistingBranchAndLeavesItAlone() async throws {
    let repo = try makeRepo(fileCount: 1)
    let runner = GitCommandRunner(launchEnvironment: testEnvironment())
    let head = try await Self.output(of: GitCommand.verifyCommit("HEAD"), in: repo, runner: runner)
    try Self.shell("git branch cos/x && git switch -q cos/x && git commit -q --allow-empty -m theirs && git switch -q main", in: repo)
    let theirTip = try await Self.output(of: GitCommand.verifyCommit("refs/heads/cos/x"), in: repo, runner: runner)

    do {
      _ = try await runner.run(GitCommand.createBranchRef("cos/x", at: head), in: repo)
      XCTFail("create-only update-ref must refuse an existing branch")
    } catch is GitProcessFailure {}
    let tipAfter = try await Self.output(of: GitCommand.verifyCommit("refs/heads/cos/x"), in: repo, runner: runner)
    XCTAssertEqual(tipAfter, theirTip)
  }

  /// Homebrew git ships translations: under LANG=es_MX git's messages come out in Spanish. An
  /// `LC_ALL=C` override must win over the launch environment's locale.
  func testEnvironmentOverrideForcesEnglishGitMessages() async throws {
    let repo = try makeRepo(fileCount: 1)
    var spanish = ProcessInfo.processInfo.environment
    spanish["LANG"] = "es_MX.UTF-8"
    spanish["LC_ALL"] = "es_MX.UTF-8"
    let runner = GitCommandRunner(launchEnvironment: ProcessLaunchEnvironment(base: spanish), environmentOverrides: ["LC_ALL": "C"])
    do {
      _ = try await runner.run(["show", "not-a-real-ref"], in: repo)
      XCTFail("expected GitProcessFailure")
    } catch let failure as GitProcessFailure {
      XCTAssertTrue(failure.standardError.contains("unknown revision"), failure.standardError)
    }
  }

  func testEnvironmentOverrideCannotReintroduceGitVariables() async throws {
    let repo = try makeRepo(fileCount: 1)
    let bogusGitDir = FileManager.default.temporaryDirectory.appendingPathComponent("gitpanelcore-bogus-\(UUID().uuidString)/.git").path
    let runner = GitCommandRunner(launchEnvironment: testEnvironment(), environmentOverrides: ["GIT_DIR": bogusGitDir])
    let snapshot = GitStatusParser.parse(try await runner.run(GitCommand.status(), in: repo).standardOutput)
    XCTAssertEqual(snapshot.branch.headName, "main")
  }

  private static func output(of arguments: [String], in directory: URL, runner: GitCommandRunner) async throws -> String {
    let data = try await runner.run(arguments, in: directory).standardOutput
    return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
  }
}

/// A login environment that answers only once the test opens its gate.
private final class GatedEnvironmentResolver: UserEnvironmentResolving, @unchecked Sendable {
  private let answer: [String: String]
  private let gate = DispatchSemaphore(value: 0)
  private let lock = NSLock()
  private var isOpen = false

  init(answer: [String: String]) {
    self.answer = answer
  }

  func resolve() -> UserEnvironmentResolution {
    _ = gate.wait(timeout: .now() + 30)
    return UserEnvironmentResolution(environment: answer)
  }

  /// Lets the resolver answer. Idempotent.
  func open() {
    let wasOpen = lock.withLock {
      defer { isOpen = true }
      return isOpen
    }
    if !wasOpen { gate.signal() }
  }
}
