import CommandOSShell
import Darwin
import Foundation
import TerminalCore
import XCTest

@testable import SessionPaneCore

/// Quit ends every session of every registry: a real zsh leader plus a perl child in its process group,
/// both ignoring SIGTERM (the shape of the Codex session that outlived the app). Every wait is bounded,
/// and each test kills its own leftovers.
final class LiveSessionRegistriesTests: XCTestCase {
  private var leftovers: [ProcessIdentity] = []

  override func tearDown() {
    for recorded in leftovers {
      guard let live = ProcessIdentity.capture(pid: recorded.pid), recorded.authorizesSignal(matching: live)
      else { continue }
      kill(recorded.pid, SIGKILL)
    }
    leftovers = []
    FixtureSessionReaper.killLeftoverSessions()
    super.tearDown()
  }

  func testShutDownAllEndsEverySessionOfEveryRegistry() throws {
    let live = LiveSessionRegistries()
    let shells = SessionRegistry(launcher: makeLauncher(), liveRegistries: live)
    let agents = SessionRegistry(launcher: makeLauncher(), liveRegistries: live)
    let groups = [try launchTermIgnoringTree(in: shells), try launchTermIgnoringTree(in: agents)]
    XCTAssertTrue(groups.allSatisfy { groupMembers($0).count == 2 }, "each group: zsh + its child")

    let started = Date()
    let reports = live.shutDownAll()
    let elapsed = Date().timeIntervalSince(started)

    XCTAssertEqual(reports.count, 2)
    XCTAssertEqual(reports.flatMap(\.survivors), [])
    XCTAssertLessThan(elapsed, 2.0, "quit must never hang")
    for group in groups {
      XCTAssertTrue(waitUntil { self.groupMembers(group).isEmpty }, "process group \(group) is gone")
    }
    XCTAssertEqual(shells.activeSessionIDs, [])
    XCTAssertEqual(agents.activeSessionIDs, [])
  }

  /// Closing a tile detaches its pane, then tears it down on a background queue. Quitting before that
  /// teardown ends must still end the pane's processes.
  func testShutDownAllEndsAPaneDetachedForABackgroundClose() throws {
    let live = LiveSessionRegistries()
    let registry = SessionRegistry(launcher: makeLauncher(), liveRegistries: live)
    let group = try launchTermIgnoringTree(in: registry)
    let closing = try XCTUnwrap(registry.detach(try XCTUnwrap(registry.activeSessionIDs.first)))

    let reports = live.shutDownAll()

    XCTAssertEqual(reports.count, 1)
    XCTAssertTrue(waitUntil { self.groupMembers(group).isEmpty }, "process group \(group) is gone")
    withExtendedLifetime(closing) {}
  }

  /// The app's registries are built with the default list; quitting shuts down `.shared`.
  func testARegistryJoinsTheSharedListByDefault() throws {
    let registry = SessionRegistry(launcher: makeLauncher())
    let group = try launchTermIgnoringTree(in: registry)

    LiveSessionRegistries.shared.shutDownAll()

    XCTAssertTrue(waitUntil { self.groupMembers(group).isEmpty }, "process group \(group) is gone")
    XCTAssertEqual(registry.activeSessionIDs, [])
  }

  // MARK: - Fixture

  private func makeLauncher() -> SessionLauncher {
    SessionLauncher(launchEnvironment: ProcessLaunchEnvironment(base: [:]))
  }

  /// Launch zsh with a background perl child, both ignoring SIGTERM; wait (bounded) until the child is
  /// up. Returns the process group (the leader's pid).
  private func launchTermIgnoringTree(in registry: SessionRegistry) throws -> pid_t {
    let script = #"trap '' TERM; perl -e '$SIG{TERM}="IGNORE"; sleep 30' & wait"#
    let id = try registry.create(
      request: SessionLaunchRequest(
        commandName: "zsh", configuredExecutablePath: "/bin/zsh", arguments: ["-f", "-c", script],
        projectDirectory: NSTemporaryDirectory()))
    let leader = try XCTUnwrap(registry.pane(id)).session.childPID
    XCTAssertTrue(waitUntil(timeout: 5) { self.groupMembers(leader).count == 2 }, "the child started")
    leftovers += groupMembers(leader).compactMap(ProcessIdentity.capture(pid:))
    return leader
  }

  /// Every pid whose process group is `processGroup` (zombies included).
  private func groupMembers(_ processGroup: pid_t) -> [pid_t] {
    let groupSelector = UInt32(2)  // PROC_PGRP_ONLY
    var pids = [pid_t](repeating: 0, count: 256)
    let bytes = pids.withUnsafeMutableBytes { raw in
      proc_listpids(groupSelector, UInt32(processGroup), raw.baseAddress, Int32(raw.count))
    }
    guard bytes > 0 else { return [] }
    return pids.prefix(Int(bytes) / MemoryLayout<pid_t>.size).filter { $0 > 0 }
  }

  @discardableResult
  private func waitUntil(timeout: TimeInterval = 2, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if condition() { return true }
      usleep(5_000)
    }
    return condition()
  }
}
