import CommandOSShell
import Darwin
import Foundation
import SessionPaneCore
import XCTest

/// Agent panes running a fake CLI — `perl -e <script>` on a real PTY through `SessionRegistry`, never a
/// real agent CLI. `$ARGV[0]` is a scratch folder under /private/tmp the script may write to. `close()`
/// SIGKILLs every process the panes started that is still the same process (pid + start time), then
/// closes the panes, so a failed test leaves nothing running.
final class FakeCLIPanes: @unchecked Sendable {
  let registry = SessionRegistry(launcher: SessionLauncher(launchEnvironment: ProcessLaunchEnvironment(base: [:])))
  let scratch: URL
  private let lock = NSLock()
  private var trees: [TrackedProcessTree] = []

  init() throws {
    scratch = URL(fileURLWithPath: "/private/tmp").appendingPathComponent("commandos-i1c-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
  }

  /// Starts a pane in `projectID` and waits until its script has run `ready()` (a file).
  @discardableResult
  func launch(projectID: String = "project", id: UUID = UUID(), _ body: String) throws -> SessionPane {
    let ready = scratch.appendingPathComponent("ready-\(id.uuidString)").path
    let script = "use POSIX; $| = 1; sub ready { open(my $r, '>', '\(ready)'); close $r } " + body
    let request = SessionLaunchRequest(
      commandName: "perl", configuredExecutablePath: "/usr/bin/perl", arguments: ["-e", script, scratch.path],
      projectDirectory: scratch.path)
    try registry.create(
      request: request, metadata: SessionPaneMetadata(kind: .agent, label: "fake", projectID: projectID), id: id,
      baseEnvironment: ["PATH": "/usr/bin:/bin"])
    let pane = try XCTUnwrap(registry.pane(id))
    if let root = ProcessStartIdentity.read(pid: pane.session.childPID) {
      lock.withLock { trees.append(TrackedProcessTree(root: root)) }
    }
    XCTAssertTrue(Self.waitUntil { FileManager.default.fileExists(atPath: ready) }, "the fake CLI never got ready")
    lock.withLock { trees }.forEach { $0.refresh() }
    return pane
  }

  /// Records what every pane's process has started so far: a child whose parent ends later is no longer
  /// under it, and `close()` ends only what was recorded.
  func recordTrees() {
    lock.withLock { trees }.forEach { $0.refresh() }
  }

  /// The root's identity, read as the launcher reads it at spawn.
  func root(of pane: SessionPane) throws -> ProcessStartIdentity {
    try XCTUnwrap(ProcessStartIdentity.read(pid: pane.session.childPID))
  }

  func close() {
    let trees = lock.withLock { self.trees }
    trees.forEach { $0.refresh() }
    for tree in trees {
      for process in tree.descendants + [tree.root] where process.isStillPresent { kill(process.pid, SIGKILL) }
    }
    for id in registry.activeSessionIDs { registry.close(id) }
    try? FileManager.default.removeItem(at: scratch)
  }

  /// Polls up to 5 s.
  static func waitUntil(_ condition: () -> Bool) -> Bool {
    for _ in 0..<250 where !condition() { usleep(20_000) }
    return condition()
  }
}
