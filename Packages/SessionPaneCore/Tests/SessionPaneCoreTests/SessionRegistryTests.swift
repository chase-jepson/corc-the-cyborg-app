import CommandOSShell
import Darwin
import Foundation
import TerminalCore
import XCTest

@testable import SessionPaneCore

/// Uses `/bin/cat` as the fixture process — a trivial, always-available echo loop, never a real agent
/// CLI (phase 1 discipline: zero real agent launches).
final class SessionRegistryTests: XCTestCase {
  /// Kill any fixture session a test left running — even a failed one (a stuck teardown once left
  /// `trap '' TERM HUP INT` loops running after the suite).
  /// Every fixture this test launched (identity captured at spawn), SIGKILLed in tearDown if still
  /// running — even when the test failed.
  private let fixtures = SpawnedFixtures()
  /// The child's fd-close loop is not what these tests measure; keep load from skewing them.
  private var descriptorLimit: DescriptorLimitPin?

  override func setUp() {
    super.setUp()
    descriptorLimit = DescriptorLimitPin()
  }

  override func tearDown() {
    fixtures.killSurvivors()
    FixtureSessionReaper.killLeftoverSessions()
    descriptorLimit?.restore()
    super.tearDown()
  }

  private func makeLauncher() -> SessionLauncher {
    SessionLauncher(launchEnvironment: ProcessLaunchEnvironment(base: [:]))
  }

  private func catRequest() -> SessionLaunchRequest {
    SessionLaunchRequest(
      commandName: "cat", configuredExecutablePath: "/bin/cat",
      projectDirectory: NSTemporaryDirectory())
  }

  /// Scripts sleep briefly before exiting: a child that exits before `create` can read its identity
  /// fails the launch (`leaderIdentityUnavailable`) instead of becoming an Exited pane. zsh, not
  /// /bin/sh: /bin/sh is a trampoline that re-execs, and TerminalCore's identity capture right after
  /// spawn fails ~17% of the time across that second exec.
  private func shellRequest(_ script: String) -> SessionLaunchRequest {
    SessionLaunchRequest(
      commandName: "zsh", configuredExecutablePath: "/bin/zsh", arguments: ["-f", "-c", script],
      projectDirectory: NSTemporaryDirectory())
  }

  private func metadata(project: String) -> SessionPaneMetadata {
    SessionPaneMetadata(kind: .shell, label: "cat", projectID: project)
  }

  private func isAlive(_ pid: pid_t) -> Bool {
    kill(pid, 0) == 0
  }

  @discardableResult
  private func waitUntil(timeout: TimeInterval = 3, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if condition() { return true }
      usleep(5_000)
    }
    return condition()
  }

  func testCreateSpawnsALiveSession() throws {
    let registry = SessionRegistry(launcher: makeLauncher())
    let id = fixtures.record(registry, try registry.create(request: catRequest()))
    defer { registry.close(id) }
    let pane = try XCTUnwrap(registry.pane(id))
    XCTAssertTrue(isAlive(pane.session.childPID))
    XCTAssertEqual(registry.activeSessionIDs, [id])
  }

  /// ⟲ review-i1c B6: a pane created at a size has that terminal size from its spawn — no resize
  /// after the child may already have read the default one.
  func testAPaneCreatedAtASizeStartsAtIt() throws {
    let registry = SessionRegistry(launcher: makeLauncher())
    let id = fixtures.record(registry, try registry.create(request: catRequest(), size: PaneSize(rows: 51, columns: 173)))
    defer { registry.close(id) }
    let size = try XCTUnwrap(try XCTUnwrap(registry.pane(id)).session.windowSize())
    XCTAssertEqual([size.rows, size.columns], [51, 173])
  }

  /// ⟲ core-three I1c: a staged successor's cursor report goes straight to the child, as the pane
  /// builds it (`ESC [ row ; column R`) — the only thing this path can write.
  func testACursorReportReachesTheChild() throws {
    let registry = SessionRegistry(launcher: makeLauncher())
    let id = fixtures.record(registry, try registry.create(request: catRequest()))
    defer { registry.close(id) }
    let pane = try XCTUnwrap(registry.pane(id))

    try pane.answerCursorPosition(row: 12, column: 3, within: 1)

    XCTAssertTrue(
      waitUntil { String(decoding: pane.scrollback.snapshot.flatMap(\.bytes), as: UTF8.self).contains("[12;3R") },
      "the report never reached the child")
  }

  /// ⟲ review-i1b (corc4's ruling): a cursor report to a child that stopped reading gives up at its
  /// deadline — the read loop that delivers the staged pane's frames never wedges on it.
  func testACursorReportToAChildThatDoesNotReadGivesUpAtItsDeadline() throws {
    let registry = SessionRegistry(launcher: makeLauncher())
    let id = fixtures.record(registry, try registry.create(request: shellRequest("stty raw -echo; sleep 20")))
    defer { registry.close(id) }
    let pane = try XCTUnwrap(registry.pane(id))
    usleep(300_000)
    // Fill the child's input until the PTY takes no more.
    try? pane.session.write(Data(repeating: 0x61, count: 64 * 1_024), within: 0.3)
    let outcome = LockedOutcome()
    let done = expectation(description: "the report returned")
    Thread.detachNewThread {
      do {
        try pane.answerCursorPosition(row: 1, column: 1, within: 0.3)
        outcome.set("written")
      } catch PTYSessionError.writeTimedOut {
        outcome.set("timed out")
      } catch {
        outcome.set("\(error)")
      }
      done.fulfill()
    }

    XCTAssertEqual(XCTWaiter().wait(for: [done], timeout: 5), .completed, "the report blocked past its deadline")
    XCTAssertEqual(outcome.value, "timed out")
  }

  func testCloseTerminatesOnlyThatSessionsProcess() throws {
    let registry = SessionRegistry(launcher: makeLauncher())
    let idA = fixtures.record(registry, try registry.create(request: catRequest()))
    let idB = fixtures.record(registry, try registry.create(request: catRequest()))
    let pidA = try XCTUnwrap(registry.pane(idA)).session.childPID
    let pidB = try XCTUnwrap(registry.pane(idB)).session.childPID
    defer { registry.close(idB) }

    _ = registry.close(idA)

    XCTAssertTrue(waitUntil { !self.isAlive(pidA) }, "session A's process should be terminated")
    XCTAssertTrue(isAlive(pidB), "closing session A must never terminate session B's process")
    XCTAssertNil(registry.pane(idA))
    XCTAssertNotNil(registry.pane(idB))
  }

  func testCloseRemovesPaneFromRegistry() throws {
    let registry = SessionRegistry(launcher: makeLauncher())
    let id = fixtures.record(registry, try registry.create(request: catRequest()))
    _ = registry.close(id)
    XCTAssertNil(registry.pane(id))
    XCTAssertEqual(registry.activeSessionIDs, [])
  }

  func testScrollbackIsBoundedForALiveSession() throws {
    let cap = ScrollbackCap(maxBytes: 2_000)
    let registry = SessionRegistry(launcher: makeLauncher(), scrollbackCap: cap)
    let id = fixtures.record(registry, try registry.create(request: catRequest()))
    defer { registry.close(id) }
    let pane = try XCTUnwrap(registry.pane(id))

    // cat echoes stdin -> stdout over the SAME pty; raw line discipline means no double tty echo. Write
    // well over the cap so eviction must have run by the time we assert.
    let chunk = Data(repeating: 0x42, count: 500)
    for _ in 0..<10 {
      try pane.session.write(chunk)
    }

    XCTAssertTrue(
      waitUntil { pane.scrollback.currentByteCount > 0 }, "scrollback should receive echoed output")
    XCTAssertLessThanOrEqual(pane.scrollback.currentByteCount, cap.maxBytes)
  }

  // MARK: Activity — exit and output capture

  func testExitIsRecordedWithStatus() throws {
    let registry = SessionRegistry(launcher: makeLauncher())
    let id = fixtures.record(registry, try registry.create(request: shellRequest("sleep 0.3; exit 3")))
    defer { registry.close(id) }
    let pane = try XCTUnwrap(registry.pane(id))
    XCTAssertTrue(
      waitUntil { pane.activity.snapshot().exit != nil }, "the drain thread should record the exit")
    XCTAssertEqual(pane.activity.snapshot().exit, .code(3))
    XCTAssertEqual(
      PaneStatusClassifier.classify(
        pane.activity.snapshot(), kind: pane.metadata.kind, nowNanos: PaneClock.nowNanos()),
      .exited(.code(3)))
  }

  /// `seq 5` in a shell pane must not staircase: the terminal turns each newline into CR LF.
  func testNewlinesReachTheViewAsCarriageReturnLineFeed() throws {
    let registry = SessionRegistry(launcher: makeLauncher())
    let id = fixtures.record(registry, try registry.create(request: shellRequest("sleep 0.2; printf 'a\\nb\\n'; sleep 0.3")))
    defer { registry.close(id) }
    let pane = try XCTUnwrap(registry.pane(id))
    let output = { String(decoding: pane.scrollback.snapshot.flatMap(\.bytes), as: UTF8.self) }
    XCTAssertTrue(waitUntil { output().contains("b") }, "the shell should print")
    XCTAssertTrue(output().contains("a\r\nb\r\n"), output().debugDescription)
  }

  func testOutputAdvancesLastOutput() throws {
    let registry = SessionRegistry(launcher: makeLauncher())
    let id = fixtures.record(registry, try registry.create(request: catRequest()))
    defer { registry.close(id) }
    let pane = try XCTUnwrap(registry.pane(id))
    XCTAssertNil(pane.activity.snapshot().lastOutputAtNanos)

    try pane.session.write(Data("hello".utf8))
    XCTAssertTrue(waitUntil { pane.activity.snapshot().lastOutputAtNanos != nil })
    let first = try XCTUnwrap(pane.activity.snapshot().lastOutputAtNanos)
    XCTAssertGreaterThanOrEqual(first, pane.activity.snapshot().launchedAtNanos)

    try pane.session.write(Data("again".utf8))
    XCTAssertTrue(waitUntil { (pane.activity.snapshot().lastOutputAtNanos ?? 0) > first })
  }

  /// M1, end to end: a real child that redraws on SIGWINCH. Resizing through the pane must not read as
  /// the child working (the redraw still reaches the scrollback).
  func testRedrawAfterAPaneResizeIsNotRecordedAsOutput() throws {
    let registry = SessionRegistry(launcher: makeLauncher())
    let id = fixtures.record(registry, try registry.create(
      request: shellRequest("trap 'print redraw' WINCH; while true; do sleep 0.05; done")))
    defer { registry.close(id) }
    let pane = try XCTUnwrap(registry.pane(id))
    usleep(200_000)  // let zsh install the trap

    try pane.resize(rows: 30, columns: 100)

    XCTAssertTrue(
      waitUntil { String(decoding: pane.scrollback.snapshot.flatMap(\.bytes), as: UTF8.self).contains("redraw") },
      "the child should have redrawn")
    XCTAssertNil(pane.activity.snapshot().lastOutputAtNanos)
  }

  // MARK: Listing and relaunch

  func testPanesFilteredByProjectAndOrderedByLaunch() throws {
    let registry = SessionRegistry(launcher: makeLauncher())
    let first = fixtures.record(registry, try registry.create(request: catRequest(), metadata: metadata(project: "/private/tmp/a")))
    let other = fixtures.record(registry, try registry.create(request: catRequest(), metadata: metadata(project: "/private/tmp/b")))
    let second = fixtures.record(registry, try registry.create(request: catRequest(), metadata: metadata(project: "/private/tmp/a")))
    defer { [first, other, second].forEach { registry.close($0) } }

    XCTAssertEqual(registry.panes(projectID: "/private/tmp/a").map(\.id), [first, second])
    XCTAssertEqual(registry.panes(projectID: "/private/tmp/b").map(\.id), [other])
    XCTAssertEqual(registry.panes(projectID: "/private/tmp/none").map(\.id), [])
  }

  func testExitedPaneStaysListedUntilClose() throws {
    let registry = SessionRegistry(launcher: makeLauncher())
    let id = fixtures.record(registry, try registry.create(
      request: shellRequest("sleep 0.3; exit 0"), metadata: metadata(project: "/private/tmp/a")))
    let pane = try XCTUnwrap(registry.pane(id))
    XCTAssertTrue(waitUntil { pane.activity.snapshot().exit != nil })

    XCTAssertEqual(registry.panes(projectID: "/private/tmp/a").map(\.id), [id])
    registry.close(id)
    XCTAssertEqual(registry.panes(projectID: "/private/tmp/a").map(\.id), [])
  }

  func testRelaunchSpawnsNewPidFromSameRequest() throws {
    let registry = SessionRegistry(launcher: makeLauncher())
    let oldID = fixtures.record(registry, try registry.create(request: catRequest(), metadata: metadata(project: "/private/tmp/a")))
    let oldPID = try XCTUnwrap(registry.pane(oldID)).session.childPID

    let newID = fixtures.record(registry, try registry.relaunch(oldID))
    defer { registry.close(newID) }

    let newPane = try XCTUnwrap(registry.pane(newID))
    XCTAssertNotEqual(newID, oldID)
    XCTAssertNotEqual(newPane.session.childPID, oldPID)
    XCTAssertEqual(newPane.request.arguments, catRequest().arguments)
    XCTAssertEqual(newPane.request.configuredExecutablePath, "/bin/cat")
    XCTAssertEqual(newPane.metadata, metadata(project: "/private/tmp/a"))
    XCTAssertNil(registry.pane(oldID), "the old pane must be unregistered")
    XCTAssertTrue(waitUntil { !self.isAlive(oldPID) }, "the old process must be stopped")
  }

  /// ⟲ Review-envretry L2: a pane created over the base its caller read starts with that base, not the
  /// launcher's current one. A relaunch is a new start: it reads the launcher's current base.
  func testCreateUsesTheBaseItsCallerReadAndARelaunchReadsTheCurrentOne() throws {
    let current = ["PATH": "/usr/bin:/bin", "WHICH_BASE": "current"]
    let registry = SessionRegistry(launcher: SessionLauncher(launchEnvironment: ProcessLaunchEnvironment(base: current)))
    let request = shellRequest("sleep 0.2; print -r -- \"base=$WHICH_BASE.\"; sleep 0.3")
    let oldID = fixtures.record(
      registry,
      try registry.create(request: request, baseEnvironment: ["PATH": "/usr/bin:/bin", "WHICH_BASE": "given"]))
    let old = try XCTUnwrap(registry.pane(oldID))
    XCTAssertTrue(waitUntil { self.output(of: old).contains("base=") }, "the shell never printed")

    let newID = fixtures.record(registry, try registry.relaunch(oldID))
    defer { registry.close(newID) }

    let new = try XCTUnwrap(registry.pane(newID))
    XCTAssertTrue(waitUntil { self.output(of: new).contains("base=") }, "the relaunched shell never printed")
    XCTAssertTrue(output(of: old).contains("base=given."), output(of: old).debugDescription)
    XCTAssertTrue(output(of: new).contains("base=current."), output(of: new).debugDescription)
  }

  private func output(of pane: SessionPane) -> String {
    String(decoding: pane.scrollback.snapshot.flatMap(\.bytes), as: UTF8.self)
  }

  /// L1: the old pane's teardown (bounded, but at least ~500 ms here: its child ignores HUP, TERM and
  /// INT, so only the SIGKILL stage ends it) must not hold up the caller — Relaunch runs on the main
  /// thread. Behavioral, not a stopwatch (scheduler starvation under load broke a 0.2 s bound): right
  /// after `relaunch` returns, the old child is still running. A relaunch that waited for the teardown
  /// would only return once it was dead.
  func testRelaunchDoesNotWaitForTheOldPanesTeardown() throws {
    let registry = SessionRegistry(launcher: makeLauncher())
    let stubborn = shellRequest("trap '' TERM HUP INT; while true; do sleep 0.05; done")
    let oldID = fixtures.record(registry, try registry.create(request: stubborn))
    let oldPID = try XCTUnwrap(registry.pane(oldID)).session.childPID
    usleep(200_000)  // let zsh install the traps

    let newID = fixtures.record(registry, try registry.relaunch(oldID))
    let oldStillRunning = ProcessIdentity.capture(pid: oldPID) != nil  // a zombie reads as not running
    defer { registry.close(newID) }

    XCTAssertTrue(oldStillRunning, "relaunch waited for the old pane's teardown")
    XCTAssertNil(registry.pane(oldID))
    XCTAssertTrue(waitUntil(timeout: 5) { !self.isAlive(oldPID) }, "the old process must still be stopped")
  }

  func testRelaunchOfUnknownPaneThrows() {
    let registry = SessionRegistry(launcher: makeLauncher())
    let ghost = UUID()
    XCTAssertThrowsError(try registry.relaunch(ghost)) { error in
      XCTAssertEqual(error as? SessionRegistryError, .unknownPane(ghost))
    }
  }

  func testDetachUnregistersWithoutStopping() throws {
    let registry = SessionRegistry(launcher: makeLauncher())
    let id = fixtures.record(registry, try registry.create(request: catRequest()))
    let pane = try XCTUnwrap(registry.detach(id))
    XCTAssertNil(registry.pane(id))
    XCTAssertTrue(isAlive(pane.session.childPID), "detach hands teardown to the caller")
    pane.close()
    XCTAssertTrue(waitUntil { !self.isAlive(pane.session.childPID) })
  }
}

final class SessionRegistryLaunchOrderTests: XCTestCase {
  /// Every fixture this test launched (identity captured at spawn), SIGKILLed in tearDown if still
  /// running — even when the test failed.
  private let fixtures = SpawnedFixtures()
  /// The child's fd-close loop is not what these tests measure; keep load from skewing them.
  private var descriptorLimit: DescriptorLimitPin?

  override func setUp() {
    super.setUp()
    descriptorLimit = DescriptorLimitPin()
  }

  override func tearDown() {
    fixtures.killSurvivors()
    FixtureSessionReaper.killLeftoverSessions()
    descriptorLimit?.restore()
    super.tearDown()
  }

  func testLaunchOrderMergesTwoRegistriesByLaunchTime() throws {
    let launcher = SessionLauncher(launchEnvironment: ProcessLaunchEnvironment(base: [:]))
    let shells = SessionRegistry(launcher: launcher)
    let agents = SessionRegistry(launcher: launcher)
    let request = SessionLaunchRequest(
      commandName: "cat", configuredExecutablePath: "/bin/cat", projectDirectory: NSTemporaryDirectory())
    let project = NSTemporaryDirectory()
    let shell1 = fixtures.record(shells, try shells.create(request: request))
    let agent = fixtures.record(agents, try agents.create(request: request))
    let shell2 = fixtures.record(shells, try shells.create(request: request))
    defer {
      shells.close(shell1)
      shells.close(shell2)
      agents.close(agent)
    }

    let merged = SessionRegistry.launchOrder(
      shells.panes(projectID: project) + agents.panes(projectID: project))
    XCTAssertEqual(merged.map(\.id), [shell1, agent, shell2])
  }
}

/// codex-cli 0.157.1 asks for the terminal's colors at start and never draws when the answer is late.
final class SessionRegistryColorQueryTests: XCTestCase {
  /// Every fixture this test launched (identity captured at spawn), SIGKILLed in tearDown if still
  /// running — even when the test failed.
  private let fixtures = SpawnedFixtures()
  /// The child's fd-close loop is not what these tests measure; keep load from skewing them.
  private var descriptorLimit: DescriptorLimitPin?

  override func setUp() {
    super.setUp()
    descriptorLimit = DescriptorLimitPin()
  }

  override func tearDown() {
    fixtures.killSurvivors()
    FixtureSessionReaper.killLeftoverSessions()
    descriptorLimit?.restore()
    super.tearDown()
  }

  private func shellRequest(_ script: String) -> SessionLaunchRequest {
    SessionLaunchRequest(
      commandName: "zsh", configuredExecutablePath: "/bin/zsh", arguments: ["-f", "-c", script],
      projectDirectory: NSTemporaryDirectory())
  }

  private func makeLauncher() -> SessionLauncher {
    SessionLauncher(launchEnvironment: ProcessLaunchEnvironment(base: [:]))
  }

  private func waitUntil(timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if condition() { return true }
      usleep(5_000)
    }
    return condition()
  }

  /// Asks for the background color in raw mode and prints what came back (ESC shown as `<ESC>`), or
  /// NONE when nothing arrived within 2 s — the reply has no newline, so only raw mode sees it.
  private let colorQueryScript = """
    stty raw -echo
    printf '\\033]11;?\\033\\\\'
    if IFS= read -r -t 2 -k 25 reply; then print -rn -- "GOT:${reply//$'\\e'/<ESC>}"; else print -rn NONE; fi
    stty sane
    sleep 0.3
    """

  private func output(of pane: SessionPane) -> String {
    String(decoding: pane.scrollback.snapshot.flatMap(\.bytes), as: UTF8.self)
  }

  func testColorQueryIsAnsweredWithoutAnyViewAttached() throws {
    let registry = SessionRegistry(launcher: makeLauncher())
    let colors = TerminalColors(
      foreground: .init(red: 0xFFFF, green: 0xFFFF, blue: 0xFFFF),
      background: .init(red: 0x0000, green: 0x1111, blue: 0x2222))
    let id = fixtures.record(registry, try registry.create(request: shellRequest(colorQueryScript), answeringColorQueriesWith: colors))
    defer { registry.close(id) }
    let pane = try XCTUnwrap(registry.pane(id))
    XCTAssertTrue(
      waitUntil(timeout: 5) { self.output(of: pane).contains("GOT:") || self.output(of: pane).contains("NONE") })
    XCTAssertTrue(output(of: pane).contains("GOT:<ESC>]11;rgb:0000/1111/2222<ESC>\\"), output(of: pane))
  }

  /// A registry-wide default answers every pane it launches — including a relaunch — so a codex
  /// started by hand in a shell pane draws.
  func testRegistryDefaultColorsAnswerEveryPaneIncludingARelaunch() throws {
    let colors = TerminalColors(
      foreground: .init(red: 0xFFFF, green: 0xFFFF, blue: 0xFFFF),
      background: .init(red: 0x0000, green: 0x1111, blue: 0x2222))
    let registry = SessionRegistry(launcher: makeLauncher(), answeringColorQueriesWith: colors)
    let id = fixtures.record(registry, try registry.create(request: shellRequest(colorQueryScript)))
    let pane = try XCTUnwrap(registry.pane(id))
    XCTAssertTrue(waitUntil(timeout: 5) { self.output(of: pane).contains("GOT:") || self.output(of: pane).contains("NONE") })
    XCTAssertTrue(output(of: pane).contains("GOT:<ESC>]11;rgb:0000/1111/2222<ESC>\\"), output(of: pane))

    let relaunchedID = fixtures.record(registry, try registry.relaunch(id))
    defer { registry.close(relaunchedID) }
    let relaunched = try XCTUnwrap(registry.pane(relaunchedID))
    XCTAssertTrue(
      waitUntil(timeout: 5) { self.output(of: relaunched).contains("GOT:") || self.output(of: relaunched).contains("NONE") })
    XCTAssertTrue(output(of: relaunched).contains("GOT:<ESC>]11;rgb:0000/1111/2222<ESC>\\"), output(of: relaunched))
  }

  /// Shells and other panes that do not ask for it are unchanged: the query waits for the view.
  func testColorQueryIsLeftToTheViewByDefault() throws {
    let registry = SessionRegistry(launcher: makeLauncher())
    let id = fixtures.record(registry, try registry.create(request: shellRequest(colorQueryScript)))
    defer { registry.close(id) }
    let pane = try XCTUnwrap(registry.pane(id))
    XCTAssertTrue(waitUntil(timeout: 5) { self.output(of: pane).contains("NONE") }, output(of: pane))
  }
}

private final class LockedOutcome: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: String?

  func set(_ value: String) { lock.withLock { stored = value } }
  var value: String? { lock.withLock { stored } }
}
