import CommandOSShell
import Darwin
import Foundation
import XCTest

@testable import SessionPaneCore
@testable import TerminalCore

/// A pane whose child is still between fork and exec has no identity to anchor a teardown on. Closing
/// it, or quitting, must still end it: by pid (and group), which is safe while the child is unreaped.
/// The child is held before exec here with the test-only hold fd.
final class PreExecTeardownTests: XCTestCase {
  private var holds: [[Int32]] = []

  override func tearDown() {
    FixtureSessionReaper.killLeftoverSessions()
    holds.flatMap { $0 }.forEach { close($0) }
    holds = []
    super.tearDown()
  }

  func testClosingAPaneStillBeforeExecEndsIt() throws {
    let (pane, pid) = try heldPane()
    XCTAssertNil(pane.session.execIdentity(waitingUpTo: 0.1), "the child is held before exec")

    pane.close()

    XCTAssertTrue(waitUntilGone(pid), "a pane closed before its exec is gone")
  }

  func testQuitEndsAPaneStillBeforeExec() throws {
    let live = LiveSessionRegistries()
    let registry = SessionRegistry(
      launcher: SessionLauncher(launchEnvironment: ProcessLaunchEnvironment(base: [:])), liveRegistries: live)
    let (pane, pid) = try heldPane()
    registry.registerForTesting(pane)

    live.shutDownAll()

    XCTAssertTrue(waitUntilGone(pid), "a pane still before exec at quit is gone")
  }

  // MARK: - Fixture

  /// A pane whose `sleep 30` child is held before exec (and a drain thread, so it is reaped once dead).
  private func heldPane() throws -> (SessionPane, pid_t) {
    var hold: [Int32] = [-1, -1]
    XCTAssertEqual(pipe(&hold), 0)
    for fd in hold { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
    holds.append(hold)
    var configuration = PTYSession.Configuration(harnessPath: "/bin/sleep", arguments: ["30"])
    configuration.holdBeforeExecForTesting = hold[0]
    let session = PTYSession(configuration: configuration)
    try session.start()
    Thread.detachNewThread { _ = try? session.readAll(sink: { _ in }) }
    let pane = SessionPane(
      id: session.sessionID, session: session, frameHost: ReattachableFrameHost(), scrollback: ScrollbackBuffer(),
      request: SessionLaunchRequest(
        commandName: "sleep", configuredExecutablePath: "/bin/sleep", projectDirectory: NSTemporaryDirectory()),
      metadata: SessionPaneMetadata(kind: .shell, label: "sleep", projectID: "/private/tmp"),
      activity: PaneActivity())
    return (pane, session.childPID)
  }

  private func waitUntilGone(_ pid: pid_t, timeout: TimeInterval = 5) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if kill(pid, 0) != 0 && errno == ESRCH { return true }
      usleep(5_000)
    }
    return kill(pid, 0) != 0 && errno == ESRCH
  }
}
