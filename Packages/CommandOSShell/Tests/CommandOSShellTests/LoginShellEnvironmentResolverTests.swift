import Darwin
import Foundation
import XCTest

@testable import CommandOSShell

/// The login-shell environment every agent and git call starts from. An interactive shell's rc files
/// can print bytes before the command's output (a cursor-shape escape) and after it (an EXIT trap);
/// only the entries between the begin and end markers count.
final class LoginShellEnvironmentResolverTests: XCTestCase {
  private let begin = LoginShellEnvironmentResolver.beginMarker
  private let end = LoginShellEnvironmentResolver.endMarker

  /// The shell's stdout: `junk`, the NUL-framed begin marker, each entry NUL-terminated, the end
  /// marker, then `trailing` — the same framing the resolver's command prints.
  private func output(junk: String = "", entries: [String], trailing: String = "") -> Data {
    Data((junk + "\u{0}\(begin)\u{0}" + entries.map { $0 + "\u{0}" }.joined() + "\(end)\u{0}" + trailing).utf8)
  }

  /// ⟲ Leading junk — a banner line, a NUL-terminated `KEY=VALUE`, a title escape and the cursor-shape
  /// escape PP0 saw (`ESC[5 q`) — never becomes a variable, and the first real entry stays whole.
  func testLeadingJunkAddsNoVariableAndLosesNone() throws {
    let data = output(
      junk: "Last login: today\n\u{0}JUNK=1\u{0}\u{1B}]0;title\u{07}\u{1B}[5 q",
      entries: ["HOME=/private/tmp/commandos-test/home", "PATH=/usr/bin"])
    let environment = try XCTUnwrap(LoginShellEnvironmentResolver.parseMarkedOutput(data))
    XCTAssertEqual(environment, ["HOME": "/private/tmp/commandos-test/home", "PATH": "/usr/bin"])
  }

  /// ⟲ Output after the end marker (an rc EXIT trap, a logout script) never becomes a variable.
  func testTrailingJunkAfterTheEndMarkerAddsNoVariable() throws {
    let data = output(entries: ["HOME=/private/tmp/commandos-test/home"], trailing: "TRAIL=1\u{0}bye\n")
    let environment = try XCTUnwrap(LoginShellEnvironmentResolver.parseMarkedOutput(data))
    XCTAssertEqual(environment, ["HOME": "/private/tmp/commandos-test/home"])
  }

  /// ⟲ No begin marker (the command never ran) or no end marker (the output was cut off) is no
  /// environment, so the resolver falls back instead of trusting a partial one.
  func testAMissingMarkerIsNoEnvironment() {
    let noBegin = Data("\u{1B}[5 qHOME=/private/tmp/commandos-test/home\u{0}\(end)\u{0}".utf8)
    let noEnd = Data("\u{0}\(begin)\u{0}HOME=/private/tmp/commandos-test/home\u{0}PA".utf8)
    XCTAssertNil(LoginShellEnvironmentResolver.parseMarkedOutput(noBegin))
    XCTAssertNil(LoginShellEnvironmentResolver.parseMarkedOutput(noEnd))
    XCTAssertNil(LoginShellEnvironmentResolver.parseMarkedOutput(Data()))
  }

  /// Values keep every `=` after the first and their newlines (`env -0` exists for this).
  func testValuesKeepEqualsSignsAndNewlines() throws {
    let data = output(entries: ["OPTS=a=b=c", "MULTI=a\nb", "EMPTY="])
    let environment = try XCTUnwrap(LoginShellEnvironmentResolver.parseMarkedOutput(data))
    XCTAssertEqual(environment, ["OPTS": "a=b=c", "MULTI": "a\nb", "EMPTY": ""])
  }

  /// ⟲ A key that is not a variable name (junk inside it, a leading digit, a dash, none at all) is
  /// dropped, never handed to a child.
  func testKeysThatAreNotVariableNamesAreDropped() throws {
    let data = output(entries: [
      "\u{1B}[5 qHOME=/x", "1BAD=x", "BAD-NAME=x", "=x", "NO_EQUALS", "GOOD_1=y", "_U=z", "__CF_USER_TEXT_ENCODING=0",
    ])
    let environment = try XCTUnwrap(LoginShellEnvironmentResolver.parseMarkedOutput(data))
    XCTAssertEqual(environment, ["GOOD_1": "y", "_U": "z", "__CF_USER_TEXT_ENCODING": "0"])
  }

  /// ⟲ A "shell" that prints something without the markers (here `echo` prints its own arguments)
  /// leaves the process environment in place, and says it ended without reporting one.
  func testAShellWithoutTheMarkersFallsBackToTheProcessEnvironment() {
    let resolution = LoginShellEnvironmentResolver(shell: "/bin/echo", environment: nil).resolve()
    // A Bool, not XCTAssertEqual: a failure must not print the whole environment into a log.
    XCTAssertTrue(resolution.environment == ProcessInfo.processInfo.environment, "no fallback")
    XCTAssertEqual(resolution.fallback, .endedWithoutEnvironment(.exited(0)))
  }

  /// ⟲ A shell that cannot start leaves the process environment in place, and says why.
  func testAShellThatCannotStartFallsBackToTheProcessEnvironment() {
    let resolution = LoginShellEnvironmentResolver(
      shell: "/private/tmp/commandos-test/no-such-shell", environment: nil
    ).resolve()
    XCTAssertTrue(resolution.environment == ProcessInfo.processInfo.environment, "no fallback")
    XCTAssertEqual(resolution.fallback, .couldNotStart(errorCode: ENOENT))
  }

  /// ⟲ An rc file that exits before the command runs falls back, with the shell's exit status.
  func testAnRcThatExitsFallsBackWithItsExitStatus() throws {
    let zdotdir = try makeZdotdir(zshrc: "exit 3\n")
    defer { try? FileManager.default.removeItem(at: zdotdir) }

    let (resolution, _) = try resolveWithDeadline(seed(zdotdir))

    XCTAssertTrue(resolution.environment == ProcessInfo.processInfo.environment, "no fallback")
    XCTAssertEqual(resolution.fallback, .endedWithoutEnvironment(.exited(3)))
  }

  /// ⟲ A real login + interactive zsh whose rc files print a banner and a cursor-shape escape first and
  /// a `KEY=VALUE` entry from an EXIT trap last: every seeded variable survives (whichever comes
  /// first), the rc's export is present, and neither the junk nor the trap's entry is a variable.
  func testARealZshWithNoisyRcFilesKeepsEveryVariable() throws {
    let zdotdir = try makeZdotdir(
      zprofile: "print 'Welcome to a noisy login'\n",
      zshrc: """
        printf '\\033[5 q'
        export FROM_RC=1
        trap 'printf "TRAIL=1\\000"' EXIT

        """)
    defer { try? FileManager.default.removeItem(at: zdotdir) }
    var seed = seed(zdotdir)
    seed["SEEDED"] = "a=b\nc"

    let (resolution, shell) = try resolveWithDeadline(seed)

    let environment = resolution.environment
    XCTAssertNil(resolution.fallback)
    XCTAssertTrue(groupIsGone(shell), "something is left in the shell's process group")
    XCTAssertEqual(environment["HOME"], zdotdir.path)
    XCTAssertEqual(environment["ZDOTDIR"], zdotdir.path)
    XCTAssertEqual(environment["SHELL"], zsh)
    XCTAssertEqual(environment["SEEDED"], "a=b\nc")
    XCTAssertNotNil(environment["PATH"])
    XCTAssertEqual(environment["FROM_RC"], "1")  // the rc ran: this is the shell's env, not the fallback
    XCTAssertNil(environment["TRAIL"])
    for key in environment.keys {
      XCTAssertTrue(LoginShellEnvironmentResolver.isVariableName(key), "junk key \(key.debugDescription)")
    }
  }

  /// ⟲ A job the rc starts in the background holds the output pipe open (here for 30 s). The output
  /// is read up to the end marker, never to end-of-file, so the environment comes back at once and
  /// whole — and the job is left running: only a shell that missed its deadline loses its jobs. The
  /// shell is reaped after the answer, so the job is checked once the shell is gone.
  func testABackgroundJobHoldingTheOutputDoesNotDelayTheEnvironment() throws {
    let zdotdir = try makeZdotdir(zshrc: """
      export FROM_RC=1
      (exec /bin/sleep 30) &!
      print -r -- $! > "$ZDOTDIR/holder.pid"

      """)
    defer { try? FileManager.default.removeItem(at: zdotdir) }
    let start = Date()

    let (resolution, shell) = try resolveWithDeadline(seed(zdotdir))

    let elapsed = Date().timeIntervalSince(start)
    let holder = try XCTUnwrap(readPid(zdotdir.appendingPathComponent("holder.pid")), "the rc never started the job")
    defer { kill(holder, SIGKILL) }
    XCTAssertNil(resolution.fallback)
    XCTAssertEqual(resolution.environment["FROM_RC"], "1")
    XCTAssertLessThan(elapsed, 5, "the read waited for the background job to close the pipe")
    XCTAssertTrue(waitUntilGone(shell), "the shell was never reaped")
    XCTAssertTrue(isRunning(holder), "a shell that answered in time had its background job killed")
  }

  /// ⟲ Review L1: an EXIT trap that hangs (here on a 60 s sleep) does not hold back an environment
  /// that is complete: the answer comes once the end marker is read, while the shell still runs its
  /// trap. The deadline still holds for that shell: the clock stays short of it until the test has
  /// the answer and has seen the trap's sleep running, then passes it, and the shell's whole group
  /// is killed.
  func testAHungExitTrapDoesNotDelayTheEnvironmentAndItsGroupIsKilledAtTheDeadline() throws {
    let zdotdir = try makeZdotdir(zshrc: """
      export FROM_RC=1
      trap '/bin/sleep 60 & print -r -- $! > "$ZDOTDIR/trap.tmp" && /bin/mv "$ZDOTDIR/trap.tmp" "$ZDOTDIR/trap.pid"; wait' EXIT

      """)
    defer { try? FileManager.default.removeItem(at: zdotdir) }
    let pidFile = zdotdir.appendingPathComponent("trap.pid")
    defer { if let sleep = readPid(pidFile) { kill(sleep, SIGKILL) } }  // before the folder goes
    let clock = ManualClock()

    let (resolution, shell) = try resolveWithDeadline(seed(zdotdir), deadline: 10, uptime: { clock.now() }, limit: 5)

    XCTAssertNil(resolution.fallback)
    XCTAssertEqual(resolution.environment["FROM_RC"], "1")
    let sleep = try XCTUnwrap(waitForPid(pidFile), "the EXIT trap never started its sleep")
    XCTAssertTrue(isRunning(sleep), "the trap's sleep was killed before the deadline")
    clock.set(1_000)
    XCTAssertTrue(waitUntilGone(sleep), "the deadline passed and the trap's sleep is still running")
    XCTAssertTrue(groupIsGone(shell), "something is left in the shell's process group")
  }

  /// ⟲ An rc that never finishes (it waits on a 60 s sleep) falls back to the process environment once
  /// the deadline passes, and the kill reaches the shell's whole process group: the shell and the
  /// sleep it waits on. The injected clock passes the deadline as soon as the rc has started the sleep.
  func testAHungRcFallsBackAtTheDeadlineAndItsWholeGroupIsKilled() throws {
    let zdotdir = try makeZdotdir(zshrc: """
      export FROM_RC=1
      /bin/sleep 60 &
      print -r -- $! > "$ZDOTDIR/sleep.tmp" && /bin/mv "$ZDOTDIR/sleep.tmp" "$ZDOTDIR/sleep.pid"
      wait

      """)
    defer { try? FileManager.default.removeItem(at: zdotdir) }
    let pidFile = zdotdir.appendingPathComponent("sleep.pid")

    let (resolution, shell) = try resolveWithDeadline(
      seed(zdotdir), deadline: 10, uptime: { FileManager.default.fileExists(atPath: pidFile.path) ? 1_000 : 0 })

    let sleep = try XCTUnwrap(readPid(pidFile), "the rc never started the sleep")
    defer { kill(sleep, SIGKILL) }
    // A Bool, not XCTAssertEqual: a failure must not print the whole environment into a log.
    XCTAssertTrue(resolution.environment == ProcessInfo.processInfo.environment, "no fallback")
    XCTAssertEqual(resolution.fallback, .timedOut(after: 10))
    XCTAssertTrue(waitUntilGone(sleep), "the sleep the hung rc waited on is still running")
    XCTAssertTrue(groupIsGone(shell), "something is left in the shell's process group")
  }

  /// A hung rc costs the deadline on the real clock, and not much more. The rc writes its sleep's pid,
  /// so a broken group kill fails the test without leaving the sleep running for a minute.
  func testAHungRcFallsBackWhenTheRealDeadlinePasses() throws {
    let zdotdir = try makeZdotdir(zshrc: """
      /bin/sleep 60 &
      print -r -- $! > "$ZDOTDIR/sleep.tmp" && /bin/mv "$ZDOTDIR/sleep.tmp" "$ZDOTDIR/sleep.pid"
      wait

      """)
    defer { try? FileManager.default.removeItem(at: zdotdir) }
    let pidFile = zdotdir.appendingPathComponent("sleep.pid")
    defer { if let sleep = readPid(pidFile) { kill(sleep, SIGKILL) } }  // before the folder goes
    let start = Date()

    let (resolution, shell) = try resolveWithDeadline(seed(zdotdir), deadline: 1.5)

    let elapsed = Date().timeIntervalSince(start)
    XCTAssertTrue(resolution.environment == ProcessInfo.processInfo.environment, "no fallback")
    XCTAssertEqual(resolution.fallback, .timedOut(after: 1.5))
    XCTAssertGreaterThanOrEqual(elapsed, 1.5)
    XCTAssertLessThan(elapsed, 8, "the fallback came long after the deadline")
    XCTAssertNotNil(readPid(pidFile), "the rc never started the sleep")
    XCTAssertTrue(groupIsGone(shell), "something is left in the shell's process group")
  }

  /// ⟲ The shell's stdin is `/dev/null`, never the app's own: an rc that reads (a prompt) gets
  /// end-of-file at once instead of waiting, or eating input meant for something else. While the
  /// shell runs, the test puts a pipe holding a line on its own stdin — an inherited stdin reads it.
  func testTheShellsStdinIsDevNullNotTheAppsStdin() throws {
    let zdotdir = try makeZdotdir(zshrc: """
      [[ /dev/stdin -ef /dev/null ]] && export STDIN_IS_DEV_NULL=1
      if read -r line; then export STDIN_READ="line:$line"; else export STDIN_READ=eof; fi

      """)
    defer { try? FileManager.default.removeItem(at: zdotdir) }

    let (resolution, _) = try withStandardInput(holding: "LEAK\n") { try resolveWithDeadline(seed(zdotdir)) }

    XCTAssertNil(resolution.fallback)
    XCTAssertEqual(resolution.environment["STDIN_IS_DEV_NULL"], "1")
    XCTAssertEqual(resolution.environment["STDIN_READ"], "eof")
  }

  // MARK: - Quitting (review N2)

  /// ⟲ Quitting ends a shell that answered but hangs in its EXIT trap, with its whole group, long
  /// before its deadline (the clock here never reaches it).
  func testQuittingEndsAShellStillInItsExitTrap() throws {
    let zdotdir = try makeZdotdir(zshrc: """
      export FROM_RC=1
      trap '/bin/sleep 60 & print -r -- $! > "$ZDOTDIR/trap.tmp" && /bin/mv "$ZDOTDIR/trap.tmp" "$ZDOTDIR/trap.pid"; wait' EXIT

      """)
    defer { try? FileManager.default.removeItem(at: zdotdir) }
    let pidFile = zdotdir.appendingPathComponent("trap.pid")
    defer { if let sleep = readPid(pidFile) { kill(sleep, SIGKILL) } }  // before the folder goes
    let registry = LoginShellRegistry()
    let clock = ManualClock()

    let (resolution, shell) = try resolveWithDeadline(
      seed(zdotdir), deadline: 10, uptime: { clock.now() }, registry: registry, limit: 5)

    XCTAssertEqual(resolution.environment["FROM_RC"], "1")
    let sleep = try XCTUnwrap(waitForPid(pidFile), "the EXIT trap never started its sleep")
    XCTAssertTrue(isRunning(sleep), "the trap's sleep ended before the quit")
    registry.endRunning()
    XCTAssertTrue(waitUntilGone(sleep), "the quit left the trap's sleep running")
    XCTAssertTrue(groupIsGone(shell), "something is left in the shell's process group")
  }

  /// ⟲ Quitting ends a shell whose rc hangs, before its deadline: the resolver answers at once with
  /// the process environment, and nothing is left in the shell's group.
  func testQuittingEndsAShellWhoseRcHangs() throws {
    let zdotdir = try makeZdotdir(zshrc: """
      /bin/sleep 60 &
      print -r -- $! > "$ZDOTDIR/sleep.tmp" && /bin/mv "$ZDOTDIR/sleep.tmp" "$ZDOTDIR/sleep.pid"
      wait

      """)
    defer { try? FileManager.default.removeItem(at: zdotdir) }
    let pidFile = zdotdir.appendingPathComponent("sleep.pid")
    defer { if let sleep = readPid(pidFile) { kill(sleep, SIGKILL) } }  // before the folder goes
    let registry = LoginShellRegistry()
    Thread.detachNewThread {
      if Self.waitForFile(pidFile) { registry.endRunning() }
    }

    let (resolution, shell) = try resolveWithDeadline(seed(zdotdir), deadline: 30, registry: registry, limit: 5)

    XCTAssertTrue(resolution.environment == ProcessInfo.processInfo.environment, "no fallback")
    XCTAssertEqual(resolution.fallback, .endedWithoutEnvironment(.signaled(SIGKILL)))
    let sleep = try XCTUnwrap(readPid(pidFile), "the rc never started the sleep")
    XCTAssertTrue(waitUntilGone(sleep), "the sleep the hung rc waited on is still running")
    XCTAssertTrue(groupIsGone(shell), "something is left in the shell's process group")
  }

  /// ⟲ A shell spawned after the quit began is killed at once: the resolve ends without an
  /// environment.
  func testAShellStartedAfterTheQuitBeganIsKilledAtOnce() throws {
    let zdotdir = try makeZdotdir(zshrc: "export FROM_RC=1\n")
    defer { try? FileManager.default.removeItem(at: zdotdir) }
    let registry = LoginShellRegistry()
    registry.endRunning()

    let (resolution, shell) = try resolveWithDeadline(seed(zdotdir), registry: registry, limit: 5)

    XCTAssertNil(resolution.environment["FROM_RC"])
    XCTAssertEqual(resolution.fallback, .endedWithoutEnvironment(.signaled(SIGKILL)))
    XCTAssertTrue(groupIsGone(shell), "something is left in the shell's process group")
  }

  /// ⟲ A shell that exited in time is out of the registry before its reap, so quitting never signals
  /// its pid or group again (both may be someone else's by then): its background job lives on.
  func testQuittingLeavesTheJobsOfAShellThatExitedInTime() throws {
    let zdotdir = try makeZdotdir(zshrc: """
      export FROM_RC=1
      (exec /bin/sleep 30) &!
      print -r -- $! > "$ZDOTDIR/holder.pid"

      """)
    defer { try? FileManager.default.removeItem(at: zdotdir) }
    let registry = LoginShellRegistry()

    let (resolution, shell) = try resolveWithDeadline(seed(zdotdir), registry: registry, limit: 5)

    let holder = try XCTUnwrap(readPid(zdotdir.appendingPathComponent("holder.pid")), "the rc never started the job")
    defer { kill(holder, SIGKILL) }
    XCTAssertNil(resolution.fallback)
    XCTAssertTrue(waitUntilGone(shell), "the shell was never reaped")
    registry.endRunning()
    usleep(200_000)
    XCTAssertTrue(isRunning(holder), "quitting killed the job of a shell that exited in time")
  }

  // MARK: - Helpers

  /// Polls up to 5 s for a file an rc writes; true once it is there.
  private static func waitForFile(_ file: URL) -> Bool {
    for _ in 0..<100 where !FileManager.default.fileExists(atPath: file.path) { usleep(50_000) }
    return FileManager.default.fileExists(atPath: file.path)
  }

  /// Runs `body` with a pipe on this process's stdin that holds `text` (its write end left open, so a
  /// reader would wait for more), then puts the old stdin back.
  private func withStandardInput<T>(holding text: String, _ body: () throws -> T) throws -> T {
    var ends: [Int32] = [0, 0]
    guard pipe(&ends) == 0 else { throw POSIXError(.EMFILE) }
    let saved = dup(STDIN_FILENO)
    defer {
      if saved >= 0 {
        dup2(saved, STDIN_FILENO)
        close(saved)
      } else {
        close(STDIN_FILENO)
      }
      ends.forEach { close($0) }
    }
    let bytes = Array(text.utf8)
    XCTAssertEqual(write(ends[1], bytes, bytes.count), bytes.count)
    XCTAssertEqual(dup2(ends[0], STDIN_FILENO), STDIN_FILENO)
    return try body()
  }

  private let zsh = "/bin/zsh"

  /// A scratch ZDOTDIR with the given rc files. Skips the test where there is no zsh.
  private func makeZdotdir(zprofile: String? = nil, zshrc: String) throws -> URL {
    try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: zsh), "no zsh")
    let zdotdir = FileManager.default.temporaryDirectory
      .appendingPathComponent("commandos-login-env-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: zdotdir, withIntermediateDirectories: true)
    if let zprofile {
      try zprofile.write(to: zdotdir.appendingPathComponent(".zprofile"), atomically: true, encoding: .utf8)
    }
    try zshrc.write(to: zdotdir.appendingPathComponent(".zshrc"), atomically: true, encoding: .utf8)
    return zdotdir
  }

  /// What the shell starts with: only the scratch folder's rc files run.
  private func seed(_ zdotdir: URL) -> [String: String] {
    ["HOME": zdotdir.path, "ZDOTDIR": zdotdir.path, "PATH": "/usr/bin:/bin", "SHELL": zsh]
  }

  /// Polls for a pid file an rc writes (a temporary name, then a rename, so it is never half there).
  private func waitForPid(_ file: URL) -> Int32? {
    for _ in 0..<100 where readPid(file) == nil { usleep(50_000) }
    return readPid(file)
  }

  private func readPid(_ file: URL) -> Int32? {
    (try? String(contentsOf: file, encoding: .utf8)).flatMap { Int32($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
  }

  /// Running, not a zombie: a killed orphan stays one until launchd reaps it, and `kill(pid, 0)` still
  /// finds a zombie.
  private func isRunning(_ pid: Int32) -> Bool {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size && info.pbi_status != UInt32(SZOMB)
  }

  private func isGone(_ pid: Int32) -> Bool {
    kill(pid, 0) == -1 && errno == ESRCH
  }

  /// Polls briefly: a killed orphan is reaped by launchd, not by the resolver.
  private func waitUntilGone(_ pid: Int32) -> Bool {
    for _ in 0..<40 where !isGone(pid) { usleep(50_000) }
    return isGone(pid)
  }

  /// No process is left in the group (the shell's pid is its group's id: it leads its own session).
  private func groupIsGone(_ group: Int32) -> Bool {
    for _ in 0..<40 where !(killpg(group, 0) == -1 && errno == ESRCH) { usleep(50_000) }
    return killpg(group, 0) == -1 && errno == ESRCH
  }

  /// Resolves with a real zsh off the test thread and returns the resolution and the shell's pid
  /// (its process group's id). Fails the test after `limit` seconds instead of hanging the run on a
  /// stuck shell — and then kills the shell's whole process group first, so a stuck shell (a resolver
  /// whose own deadline is broken) never outlives the test, and checks that nothing is left in it.
  private func resolveWithDeadline(
    _ seed: [String: String], deadline: TimeInterval = LoginShellEnvironmentResolver.defaultDeadline,
    uptime: @escaping @Sendable () -> TimeInterval = BoundedProcess.awakeUptime,
    registry: LoginShellRegistry = LoginShellRegistry(), limit: TimeInterval = 30
  ) throws -> (resolution: UserEnvironmentResolution, shell: Int32) {
    let shell = SpawnedPid()
    let resolver = LoginShellEnvironmentResolver(
      shell: zsh, environment: seed, deadline: deadline, uptime: uptime, didSpawn: { shell.set($0) },
      registry: registry)
    let box = ResultBox()
    let done = DispatchSemaphore(value: 0)
    Thread.detachNewThread {
      box.resolution = resolver.resolve()
      done.signal()
    }
    guard done.wait(timeout: .now() + limit) == .success else {
      if let group = shell.value {
        killpg(group, SIGKILL)
        _ = done.wait(timeout: .now() + 5)  // the resolver reaps the shell once it is dead
        XCTAssertTrue(groupIsGone(group), "the stuck shell's process group survived the kill")
      }
      throw ShellTimedOut()
    }
    return (try XCTUnwrap(box.resolution), try XCTUnwrap(shell.value, "the shell never started"))
  }
}

/// The shell's pid, from the resolver's thread.
private final class SpawnedPid: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: Int32?

  func set(_ pid: Int32) { lock.withLock { stored = pid } }
  var value: Int32? { lock.withLock { stored } }
}

/// Hands the resolver's result from its thread back to the test (the semaphore orders the access).
private final class ResultBox: @unchecked Sendable {
  var resolution: UserEnvironmentResolution?
}

private struct ShellTimedOut: Error, CustomStringConvertible {
  var description: String { "the resolver did not answer within the test's limit" }
}
