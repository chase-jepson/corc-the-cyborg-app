import Darwin
import Foundation
import XCTest

@testable import CommandOSShell

/// The login shells quitting ends (review N2). The resolver's tests cover a real zsh; this one
/// covers the moment a real run cannot hold still: a shell that exited and is not reaped yet.
final class LoginShellRegistryTests: XCTestCase {
  /// ⟲ A shell that has exited (here before anyone reaps it) is left alone when quitting: its
  /// background job, still in its process group, lives on, as it does once the shell is reaped.
  func testQuittingLeavesAShellThatExitedButIsNotReapedYet() throws {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("commandos-registry-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let pidFile = folder.appendingPathComponent("job.pid")
    let shell = try spawnSessionLeader(
      "(exec /bin/sleep 30) & echo $! > '\(pidFile.path).tmp' && /bin/mv '\(pidFile.path).tmp' '\(pidFile.path)'")
    defer { _ = SpawnedChild.reap(shell) }
    let job = try XCTUnwrap(waitForPid(pidFile), "the shell never started its job")
    defer { kill(job, SIGKILL) }
    for _ in 0..<200 where !SpawnedChild.hasExited(shell) { usleep(10_000) }
    XCTAssertTrue(SpawnedChild.hasExited(shell), "the shell did not exit within 2 s")
    let registry = LoginShellRegistry()
    registry.add(shell)

    registry.endRunning()

    usleep(200_000)
    XCTAssertTrue(isRunning(job), "quitting killed the job of a shell that had exited")
  }

  /// `/bin/sh -c script` as the leader of a new session (its own process group), not reaped.
  private func spawnSessionLeader(_ script: String) throws -> pid_t {
    var attributes: posix_spawnattr_t?
    posix_spawnattr_init(&attributes)
    defer { posix_spawnattr_destroy(&attributes) }
    posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID))
    let argv: [UnsafeMutablePointer<CChar>?] = [strdup("/bin/sh"), strdup("-c"), strdup(script), nil]
    defer { argv.forEach { free($0) } }
    var pid: pid_t = 0
    XCTAssertEqual(posix_spawn(&pid, "/bin/sh", nil, &attributes, argv, nil), 0)
    return try XCTUnwrap(pid > 0 ? pid : nil, "the shell did not start")
  }

  private func waitForPid(_ file: URL) -> pid_t? {
    for _ in 0..<100 where !FileManager.default.fileExists(atPath: file.path) { usleep(50_000) }
    return (try? String(contentsOf: file, encoding: .utf8)).flatMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
  }

  /// Running, not a zombie.
  private func isRunning(_ pid: pid_t) -> Bool {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size && info.pbi_status != UInt32(SZOMB)
  }
}
