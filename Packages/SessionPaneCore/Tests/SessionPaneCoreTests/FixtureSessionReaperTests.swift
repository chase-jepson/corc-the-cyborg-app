import CommandOSShell
import Darwin
import Foundation
import TerminalCore
import XCTest

@testable import SessionPaneCore

/// The tearDown safety net must actually end a fixture that ignores every polite signal.
final class FixtureSessionReaperTests: XCTestCase {
  /// Safety net if the thing under test fails: SIGKILL the fixture's group only while its leader is
  /// still the same process (pid + start time) — never a recycled pid.
  private static func killGroupIfStillOurs(_ recorded: ProcessIdentity?) {
    guard let recorded, let live = ProcessIdentity.capture(pid: recorded.pid), recorded.isSameProcess(as: live)
    else { return }
    killpg(recorded.pid, SIGKILL)
  }

  func testReaperKillsALeftoverSessionThatIgnoresTermHupAndInt() throws {
    let session = PTYSession(
      configuration: .init(
        harnessPath: "/bin/zsh", arguments: ["-f", "-c", "trap '' TERM HUP INT; while true; do sleep 0.05; done"]))
    try session.start()
    Thread.detachNewThread { _ = try? session.readAll(sink: { _ in }) }
    let leader = session.childPID
    let leaderIdentity = ProcessIdentity.capture(pid: leader)
    defer { Self.killGroupIfStillOurs(leaderIdentity) }
    usleep(200_000)  // let zsh install the traps

    FixtureSessionReaper.killLeftoverSessions()

    let deadline = Date().addingTimeInterval(2)
    while Date() < deadline, kill(leader, 0) == 0 { usleep(5_000) }
    XCTAssertNotEqual(kill(leader, 0), 0, "the leftover session is gone")
  }

  /// The spawn-time record kills a fixture the test never closed (the shape of the orphaned relaunch).
  func testSpawnedFixturesKillAFixtureTheTestNeverClosed() throws {
    let registry = SessionRegistry(
      launcher: SessionLauncher(launchEnvironment: ProcessLaunchEnvironment(base: [:])),
      liveRegistries: LiveSessionRegistries())
    let fixtures = SpawnedFixtures()
    let id = fixtures.record(
      registry,
      try registry.create(
        request: SessionLaunchRequest(
          commandName: "zsh", configuredExecutablePath: "/bin/zsh",
          arguments: ["-f", "-c", "trap '' TERM HUP INT; while true; do sleep 0.05; done"],
          projectDirectory: NSTemporaryDirectory())))
    let leader = try XCTUnwrap(registry.pane(id)).session.childPID
    let leaderIdentity = ProcessIdentity.capture(pid: leader)
    defer { Self.killGroupIfStillOurs(leaderIdentity) }
    usleep(200_000)  // let zsh install the traps

    fixtures.killSurvivors()

    let deadline = Date().addingTimeInterval(2)
    while Date() < deadline, kill(leader, 0) == 0 { usleep(5_000) }
    XCTAssertNotEqual(kill(leader, 0), 0, "the fixture is gone")
  }
}
