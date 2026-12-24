import Darwin
import Foundation
import XCTest

@testable import TerminalCore

/// Every pane resize — a divider drag, maximize, restore — ends in `PTYSession.resize`. The child must
/// hear it as SIGWINCH and read the new size back, and a child exec'd straight onto the PTY (how
/// agents launch, no wrapper shell) must be the terminal's foreground process group, the group the
/// kernel sends SIGWINCH to.
final class WindowResizeTests: XCTestCase {
  /// The child's output so far; `wait(for:)` blocks (bounded) until a marker has arrived.
  private final class Output: @unchecked Sendable {
    private let condition = NSCondition()
    private var text = ""

    func append(_ bytes: Data) {
      condition.lock()
      text += String(decoding: bytes, as: UTF8.self)
      condition.broadcast()
      condition.unlock()
    }

    func wait(for marker: String, timeout: TimeInterval) -> Bool {
      let deadline = Date(timeIntervalSinceNow: timeout)
      condition.lock()
      defer { condition.unlock() }
      while !text.contains(marker) {
        if !condition.wait(until: deadline) { return text.contains(marker) }
      }
      return true
    }

    var all: String {
      condition.lock()
      defer { condition.unlock() }
      return text
    }
  }

  private let deadline: TimeInterval = 5

  /// ⟲ The size reads back: the initial one, then the last resize (a rotation's successor starts at its
  /// cell's size from it).
  func testTheWindowSizeReadsBackTheInitialSizeThenTheLastResize() throws {
    let session = PTYSession(
      configuration: .init(harnessPath: "/bin/sleep", arguments: ["5"], initialRows: 24, initialColumns: 80))
    XCTAssertNil(session.windowSize(), "before start")
    try session.start()
    let readerDone = DispatchSemaphore(value: 0)
    Thread.detachNewThread {
      _ = try? session.readAll { _ in }
      readerDone.signal()
    }
    defer {
      session.killUnreapedChild()
      XCTAssertEqual(readerDone.wait(timeout: .now() + deadline), .success, "the reader never finished")
    }

    let initial = try XCTUnwrap(session.windowSize())
    try session.resize(rows: 51, columns: 173)
    let resized = try XCTUnwrap(session.windowSize())

    XCTAssertEqual([initial.rows, initial.columns], [24, 80])
    XCTAssertEqual([resized.rows, resized.columns], [51, 173])
  }

  /// zsh, not /bin/sh: /bin/sh is a trampoline that re-execs, and `terminate()` needs the identity
  /// read right after the first exec. The trap prints the size the child reads back from its tty.
  private static let script = """
    trap 'echo "W $(stty size)"' WINCH
    echo "groups $(ps -o pgid= -o tpgid= -p $$) ready"
    while true; do sleep 0.05; done
    """

  func testAResizeReachesTheChildAsSIGWINCHWithTheNewSize() throws {
    let session = PTYSession(
      configuration: .init(
        harnessPath: "/bin/zsh", arguments: ["-f", "-c", Self.script], lineDiscipline: .defaultCooked,
        initialRows: 24, initialColumns: 80))
    try session.start()
    let output = Output()
    let readerDone = DispatchSemaphore(value: 0)
    Thread.detachNewThread {
      _ = try? session.readAll { output.append($0.bytes) }
      readerDone.signal()
    }
    defer {
      // The whole group — zsh and its sleep/stty children — so the PTY reaches EOF and the reader
      // returns, whatever the test did.
      session.killUnreapedChild()
      XCTAssertEqual(readerDone.wait(timeout: .now() + deadline), .success, "the reader never finished")
    }

    XCTAssertTrue(output.wait(for: " ready", timeout: deadline), "the child never started: \(output.all)")
    let groups = try XCTUnwrap(output.all.components(separatedBy: "groups").last?
      .split(whereSeparator: { $0.isWhitespace }).prefix(2).compactMap { pid_t($0) })
    XCTAssertEqual(groups, [session.childPID, session.childPID], "pgid and tty foreground pgid: \(output.all)")

    // Maximize, then restore: each is one isolated resize, and the child hears both.
    try session.resize(rows: 40, columns: 132)
    XCTAssertTrue(output.wait(for: "W 40 132", timeout: deadline), "no SIGWINCH for 40x132: \(output.all)")
    try session.resize(rows: 24, columns: 80)
    XCTAssertTrue(output.wait(for: "W 24 80", timeout: deadline), "no SIGWINCH for 24x80: \(output.all)")
  }


  /// perl, not zsh: zsh resets its signals itself, but perl — like Claude — keeps the mask and the
  /// ignored signals it inherits. It lists its blocked signals and how SIGINT and SIGQUIT are handled,
  /// then prints each size it hears (the trap is set before "ready").
  private static let signalKeepingScript = #"""
    use POSIX;
    $| = 1;
    sub handling { my $action = POSIX::SigAction->new; sigaction($_[0], undef, $action); $action->handler }
    my $mask = POSIX::SigSet->new;
    sigprocmask(SIG_BLOCK, POSIX::SigSet->new, $mask);
    $SIG{WINCH} = sub { my $size = `stty size`; chomp $size; print "W $size\n"; };
    print "blocked [", join(",", grep { $mask->ismember($_) } 1 .. 31), "] ";
    print "INT=", handling(SIGINT), " QUIT=", handling(SIGQUIT), " ready\n";
    select(undef, undef, undef, 0.05) while 1;
    """#

  /// Whether the thread that called `start()` had SIGWINCH blocked. Written before `started` is
  /// signaled and read after the wait, so the semaphore orders it.
  private final class StarterMask: @unchecked Sendable {
    var blocksSIGWINCH = false
  }

  /// Starts the perl child from the thread `launch` runs its body on, reads it until the test ends,
  /// and waits until it is ready.
  private func startSignalKeepingChild(
    launch: (@escaping @Sendable () -> Void) -> Void
  ) throws -> (session: PTYSession, output: Output, starter: StarterMask) {
    let session = PTYSession(
      configuration: .init(
        harnessPath: "/usr/bin/perl", arguments: ["-e", Self.signalKeepingScript], lineDiscipline: .defaultCooked,
        initialRows: 24, initialColumns: 80))
    let starter = StarterMask()
    let started = DispatchSemaphore(value: 0)
    launch {
      var mask = sigset_t()
      pthread_sigmask(SIG_BLOCK, nil, &mask)
      starter.blocksSIGWINCH = sigismember(&mask, SIGWINCH) == 1
      try? session.start()
      started.signal()
    }
    XCTAssertEqual(started.wait(timeout: .now() + deadline), .success, "start() never returned")
    let output = Output()
    let readerDone = DispatchSemaphore(value: 0)
    Thread.detachNewThread {
      _ = try? session.readAll { output.append($0.bytes) }
      readerDone.signal()
    }
    let deadline = deadline
    addTeardownBlock {
      session.killUnreapedChild()
      XCTAssertEqual(readerDone.wait(timeout: .now() + deadline), .success, "the reader never finished")
    }
    XCTAssertTrue(output.wait(for: " ready", timeout: deadline), "the child never started: \(output.all)")
    return (session, output, starter)
  }

  private func assertHearsAResizeWithNothingBlocked(_ session: PTYSession, _ output: Output) throws {
    XCTAssertTrue(output.all.contains("blocked [] "), "the child starts with signals blocked: \(output.all)")
    try session.resize(rows: 41, columns: 119)
    XCTAssertTrue(output.wait(for: "W 41 119", timeout: deadline), "no SIGWINCH for 41x119: \(output.all)")
  }

  /// F3: Relaunch and Own-copy launches start their session from a Swift concurrency thread, where
  /// macOS blocks SIGWINCH and every other asynchronous signal. A forked child keeps that mask through
  /// exec, so a resumed Claude never heard a resize and drew at 80×24 forever. This thread blocks every
  /// signal it can, so the test does not depend on how GCD sets its mask.
  func testAChildStartedFromAThreadThatBlocksSignalsStillHearsSIGWINCH() throws {
    let child = try startSignalKeepingChild { body in
      Thread.detachNewThread {
        var everySignal = sigset_t()
        sigfillset(&everySignal)
        pthread_sigmask(SIG_BLOCK, &everySignal, nil)
        body()
      }
    }
    try assertHearsAResizeWithNothingBlocked(child.session, child.output)
  }

  /// F3 on the real path: `start()` from the Swift concurrency pool, as Relaunch calls it.
  func testAChildStartedFromTheSwiftConcurrencyPoolStillHearsSIGWINCH() throws {
    let child = try startSignalKeepingChild { body in Task.detached { body() } }
    XCTAssertTrue(
      child.starter.blocksSIGWINCH,
      "precondition: pool threads no longer block SIGWINCH, so this test no longer shows F3 "
        + "(the hand-masked test still does)")
    try assertHearsAResizeWithNothingBlocked(child.session, child.output)
  }

  /// An app started with `&` by a non-interactive shell (Scripts/snapshot.sh) ignores SIGINT and
  /// SIGQUIT; a session child must still get the default actions, as in any terminal.
  func testAChildDoesNotInheritSignalsTheAppIgnores() throws {
    var ignore = sigaction()
    ignore.__sigaction_u.__sa_handler = SIG_IGN
    var previousInterrupt = sigaction()
    var previousQuit = sigaction()
    sigaction(SIGINT, &ignore, &previousInterrupt)
    sigaction(SIGQUIT, &ignore, &previousQuit)
    defer {
      sigaction(SIGINT, &previousInterrupt, nil)
      sigaction(SIGQUIT, &previousQuit, nil)
    }

    let child = try startSignalKeepingChild { body in body() }
    XCTAssertTrue(
      child.output.all.contains("INT=DEFAULT QUIT=DEFAULT ready"),
      "the child inherits ignored signals: \(child.output.all)")
  }
}
