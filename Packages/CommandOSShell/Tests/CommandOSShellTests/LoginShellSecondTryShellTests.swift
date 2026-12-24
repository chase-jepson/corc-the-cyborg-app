import Darwin
import Foundation
import XCTest

@testable import CommandOSShell

/// Owner ruling R4 with a real login + interactive zsh whose rc is slow (a 60 s sleep it waits on).
/// The deadlines run on an injected clock the test moves, so nothing waits a real 10 or 60 s; reads
/// never give up on the first try here (their clock stays at 0). Each test is bounded: every wait
/// polls for at most a few seconds, and each rc sleep is killed on the way out.
final class LoginShellSecondTryShellTests: XCTestCase {
  private let zsh = "/bin/zsh"

  /// ⟲ The first try misses its deadline: its whole group is killed and the basic environment is in
  /// use at once, with the second try running (same shell, same registry). When the second try
  /// reports, every later read — through a copy made at launch too — gets the rc's export.
  func testASlowFirstTryFallsBackAndTheSecondTryGivesLaterReadsTheLoginEnvironment() throws {
    let zdotdir = try makeZdotdir(zshrc: """
      if [[ -e "$ZDOTDIR/first.pid" ]]; then
        for i in {1..200}; do [[ -e "$ZDOTDIR/go" ]] && break; /bin/sleep 0.05; done
        export FROM_RC=1
      else
        /bin/sleep 60 &
        print -r -- $! > "$ZDOTDIR/first.tmp" && /bin/mv "$ZDOTDIR/first.tmp" "$ZDOTDIR/first.pid"
        wait
      fi

      """)
    defer { try? FileManager.default.removeItem(at: zdotdir) }
    let firstPid = zdotdir.appendingPathComponent("first.pid")
    defer { killSleep(firstPid) }
    let clock = ManualClock()
    let shells = Spawned()
    let environment = makeEnvironment(zdotdir, clock: clock, shells: shells, registry: LoginShellRegistry())
    let builtAtLaunch = environment
    let firstSleep = try XCTUnwrap(waitForPid(firstPid), "the first try's rc never started its sleep")

    clock.set(1_000)

    XCTAssertTrue(shells.waitForCount(2), "no second try started")
    let inUse = try XCTUnwrap(environment.answer)
    XCTAssertEqual(inUse.fallback, .timedOut(after: 10))
    XCTAssertEqual(inUse.secondTry, .running)
    XCTAssertTrue(inUse.environment == ProcessInfo.processInfo.environment, "not the basic environment")
    XCTAssertNil(environment.baseEnvironment["FROM_RC"])
    XCTAssertTrue(waitUntilGone(firstSleep), "the first try's sleep outlived its deadline")
    XCTAssertTrue(groupIsGone(shells.all[0]), "something is left in the first try's group")
    try Data().write(to: zdotdir.appendingPathComponent("go"))
    let final = try XCTUnwrap(finalResolution(environment), "the second try never answered")
    XCTAssertNil(final.fallback)
    XCTAssertEqual(final.environment["FROM_RC"], "1")
    XCTAssertEqual(builtAtLaunch.childEnvironment(overriding: ["A": "1"])["FROM_RC"], "1")
    XCTAssertEqual(shells.all.count, 2)
  }

  /// ⟲ A second try that is slow too ends at ITS deadline (60 s on the injected clock, not the first
  /// try's 10), with its group killed, and leaves the basic environment and the final reason.
  func testASlowSecondTryEndsAtItsOwnLongerDeadlineWithTheFinalReason() throws {
    let zdotdir = try makeZdotdir(zshrc: hangingRc)
    defer { try? FileManager.default.removeItem(at: zdotdir) }
    let firstPid = zdotdir.appendingPathComponent("first.pid")
    let secondPid = zdotdir.appendingPathComponent("second.pid")
    defer { killSleep(firstPid); killSleep(secondPid) }
    let clock = ManualClock()
    let shells = Spawned()
    let environment = makeEnvironment(zdotdir, clock: clock, shells: shells, registry: LoginShellRegistry())
    XCTAssertNotNil(waitForPid(firstPid), "the first try's rc never started its sleep")
    clock.set(1_000)
    let secondSleep = try XCTUnwrap(waitForPid(secondPid), "the second try's rc never started its sleep")

    clock.set(1_059)

    usleep(300_000)
    XCTAssertTrue(isRunning(secondSleep), "the second try ended before its own deadline")
    XCTAssertEqual(environment.answer?.secondTry, .running)
    clock.set(1_061)
    let final = try XCTUnwrap(finalResolution(environment), "the second try never ended")
    XCTAssertEqual(final.fallback, .timedOut(after: 60))
    XCTAssertEqual(final.secondTry, .failed)
    XCTAssertTrue(final.environment == ProcessInfo.processInfo.environment, "not the basic environment")
    XCTAssertTrue(waitUntilGone(secondSleep), "the second try's sleep outlived its deadline")
    XCTAssertTrue(groupIsGone(shells.all[1]), "something is left in the second try's group")
    XCTAssertEqual(shells.all.count, 2, "a third try ran")
  }

  /// ⟲ Quitting during the second try ends its shell with its whole group, long before its deadline,
  /// as it does for the first try (the app's terminate hook ends the shared registry's shells).
  func testQuittingDuringTheSecondTryEndsItsWholeGroup() throws {
    let zdotdir = try makeZdotdir(zshrc: hangingRc)
    defer { try? FileManager.default.removeItem(at: zdotdir) }
    let firstPid = zdotdir.appendingPathComponent("first.pid")
    let secondPid = zdotdir.appendingPathComponent("second.pid")
    defer { killSleep(firstPid); killSleep(secondPid) }
    let clock = ManualClock()
    let shells = Spawned()
    let registry = LoginShellRegistry()
    let environment = makeEnvironment(zdotdir, clock: clock, shells: shells, registry: registry)
    XCTAssertNotNil(waitForPid(firstPid), "the first try's rc never started its sleep")
    clock.set(1_000)
    let secondSleep = try XCTUnwrap(waitForPid(secondPid), "the second try's rc never started its sleep")

    registry.endRunning()

    XCTAssertTrue(waitUntilGone(secondSleep), "the quit left the second try's sleep running")
    XCTAssertTrue(groupIsGone(shells.all[1]), "something is left in the second try's group")
    let final = try XCTUnwrap(finalResolution(environment), "the second try never ended")
    XCTAssertEqual(final.fallback, .endedWithoutEnvironment(.signaled(SIGKILL)))
    XCTAssertEqual(final.secondTry, .failed)
  }

  // MARK: - Helpers

  /// An rc that waits on a 60 s sleep, every run. It writes the sleep's pid to `first.pid` on the
  /// first run and `second.pid` on the next (a temporary name, then a rename).
  private let hangingRc = """
    if [[ -e "$ZDOTDIR/first.pid" ]]; then name=second; else name=first; fi
    /bin/sleep 60 &
    print -r -- $! > "$ZDOTDIR/$name.tmp" && /bin/mv "$ZDOTDIR/$name.tmp" "$ZDOTDIR/$name.pid"
    wait

    """

  /// The production pairing — a login shell resolver with its second try — on the test's clock and
  /// registry. Reads never give up on the first try (their clock stays at 0).
  private func makeEnvironment(
    _ zdotdir: URL, clock: ManualClock, shells: Spawned, registry: LoginShellRegistry
  ) -> ProcessLaunchEnvironment {
    let resolver = LoginShellEnvironmentResolver(
      shell: zsh, environment: ["HOME": zdotdir.path, "ZDOTDIR": zdotdir.path, "PATH": "/usr/bin:/bin", "SHELL": zsh],
      uptime: { clock.now() }, didSpawn: { shells.add($0) }, registry: registry)
    return ProcessLaunchEnvironment(resolver: resolver, answerLimit: 15, uptime: { 0 })
  }

  /// `finalResolution()`, waited for at most 10 s.
  private func finalResolution(_ environment: ProcessLaunchEnvironment) -> UserEnvironmentResolution? {
    let done = DispatchSemaphore(value: 0)
    let box = FinalBox()
    Task.detached {
      box.set(await environment.finalResolution())
      done.signal()
    }
    return done.wait(timeout: .now() + 10) == .success ? box.value : nil
  }

  private func makeZdotdir(zshrc: String) throws -> URL {
    try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: zsh), "no zsh")
    let zdotdir = FileManager.default.temporaryDirectory
      .appendingPathComponent("commandos-second-try-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: zdotdir, withIntermediateDirectories: true)
    try zshrc.write(to: zdotdir.appendingPathComponent(".zshrc"), atomically: true, encoding: .utf8)
    return zdotdir
  }

  private func killSleep(_ pidFile: URL) {
    if let pid = readPid(pidFile) { kill(pid, SIGKILL) }
  }

  /// Polls up to 5 s for a pid file an rc writes.
  private func waitForPid(_ file: URL) -> Int32? {
    for _ in 0..<100 where readPid(file) == nil { usleep(50_000) }
    return readPid(file)
  }

  private func readPid(_ file: URL) -> Int32? {
    (try? String(contentsOf: file, encoding: .utf8)).flatMap { Int32($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
  }

  /// Running, not a zombie.
  private func isRunning(_ pid: Int32) -> Bool {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size && info.pbi_status != UInt32(SZOMB)
  }

  /// Polls up to 2 s: a killed orphan is reaped by launchd, not by the resolver.
  private func waitUntilGone(_ pid: Int32) -> Bool {
    for _ in 0..<40 where !(kill(pid, 0) == -1 && errno == ESRCH) { usleep(50_000) }
    return kill(pid, 0) == -1 && errno == ESRCH
  }

  /// No process is left in the group (the shell's pid is its group's id: it leads its own session).
  private func groupIsGone(_ group: Int32) -> Bool {
    for _ in 0..<40 where !(killpg(group, 0) == -1 && errno == ESRCH) { usleep(50_000) }
    return killpg(group, 0) == -1 && errno == ESRCH
  }
}

/// The shells' pids, in spawn order, from the resolver's thread.
private final class Spawned: @unchecked Sendable {
  private let condition = NSCondition()
  private var pids: [Int32] = []

  func add(_ pid: Int32) {
    condition.withLock {
      pids.append(pid)
      condition.broadcast()
    }
  }

  var all: [Int32] { condition.withLock { pids } }

  /// Waits up to 5 s for `count` spawns.
  func waitForCount(_ count: Int) -> Bool {
    let deadline = Date(timeIntervalSinceNow: 5)
    return condition.withLock {
      while pids.count < count {
        guard condition.wait(until: deadline) else { return pids.count >= count }
      }
      return true
    }
  }
}

private final class FinalBox: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: UserEnvironmentResolution?

  func set(_ value: UserEnvironmentResolution) { lock.withLock { stored = value } }
  var value: UserEnvironmentResolution? { lock.withLock { stored } }
}
