import Darwin
import Foundation
import XCTest

@testable import TerminalCore

/// A session's child must start with only its own terminal on 0/1/2. Nothing the app holds — another
/// session's PTY master, a pipe to some other child, an open file — may leak into it.
final class InheritedDescriptorTests: XCTestCase {
  /// `ls` itself holds two fds while it lists `/dev/fd` (the lowest free numbers, 3 and 4), measured
  /// from a shell with 3-9 closed. Those are the only unavoidable extras.
  private let probeOwnDescriptors: Set<Int32> = [3, 4]

  /// Run `/bin/ls /dev/fd` in a session and return the fd numbers it lists.
  private func childDescriptors(mechanism: SpawnMechanism) throws -> Set<Int32> {
    let session = PTYSession(
      configuration: .init(harnessPath: "/bin/ls", arguments: ["/dev/fd"], mechanism: mechanism))
    try session.start()
    var output = Data()
    _ = try session.readAll(sink: { output.append($0.bytes) })
    return Set(
      String(decoding: output, as: UTF8.self)
        .split(whereSeparator: { $0.isWhitespace })
        .compactMap { Int32($0) })
  }

  private func assertNoLeaks(mechanism: SpawnMechanism) throws {
    // A plain `open` has no FD_CLOEXEC — the shape of any app file, socket, or pipe end. Move it to a
    // high number (F_DUPFD keeps it inheritable) so it can never be confused with `ls`'s own fds.
    let opened = open("/dev/null", O_RDONLY)
    let appFile = fcntl(opened, F_DUPFD, 40)
    close(opened)
    XCTAssertGreaterThanOrEqual(appFile, 40)
    defer { close(appFile) }
    // A second live session: its master must not reach the new child. Close-on-exec placeholders hold
    // the lowest free numbers while it opens, so its master cannot land on 3 or 4; they are released
    // before the probe so `ls` gets them.
    let placeholders = (0..<2).map { _ in open("/dev/null", O_RDONLY | O_CLOEXEC) }
    let other = PTYSession(configuration: .init(harnessPath: "/bin/cat", arguments: []))
    try other.start()
    defer { _ = try? other.terminate() }
    placeholders.forEach { close($0) }
    let otherMaster = other.masterFileDescriptorForTesting
    XCTAssertFalse(probeOwnDescriptors.contains(otherMaster))

    let seen = try childDescriptors(mechanism: mechanism)
    XCTAssertFalse(seen.contains(appFile), "app fd \(appFile) leaked into the child: \(seen.sorted())")
    XCTAssertFalse(seen.contains(otherMaster), "other master \(otherMaster) leaked: \(seen.sorted())")
    XCTAssertTrue(
      seen.isSubset(of: probeOwnDescriptors.union([0, 1, 2])),
      "child fds beyond 0-2 (+ls's own 3-4): \(seen.sorted())")
    XCTAssertTrue(seen.isSuperset(of: [0, 1, 2]), "child lost its terminal: \(seen.sorted())")
  }

  func testForkptyChildInheritsOnlyItsTerminal() throws {
    try assertNoLeaks(mechanism: .forkptyControllingTerminal)
  }

  func testPosixSpawnChildInheritsOnlyItsTerminal() throws {
    try assertNoLeaks(mechanism: .posixSpawnSessionOnly)
  }

  /// The close loop must start ABOVE stderr. `ls /dev/fd` cannot pin this (it reopens a closed fd 2
  /// for its own listing), so check directly that 0, 1 and 2 are all still the terminal.
  func testStdioSurvivesAsTheTerminal() throws {
    for mechanism in [SpawnMechanism.forkptyControllingTerminal, .posixSpawnSessionOnly] {
      let session = PTYSession(
        configuration: .init(
          harnessPath: "/bin/sh",
          arguments: ["-c", "[ -t 0 ] && [ -t 1 ] && [ -t 2 ] && echo STDIO_OK"],
          mechanism: mechanism))
      try session.start()
      var output = Data()
      _ = try session.readAll(sink: { output.append($0.bytes) })
      XCTAssertTrue(
        String(decoding: output, as: UTF8.self).contains("STDIO_OK"),
        "\(mechanism): stdio not all on the terminal: \(String(decoding: output, as: UTF8.self))")
    }
  }

  /// The close loop's bound is the soft fd limit, clamped by the kernel's per-process ceiling — so an
  /// unlimited or huge soft limit cannot make every session start walk millions of numbers.
  func testCloseLimitIsTheSoftLimitClampedByTheKernelCeiling() {
    var kernelCeiling: Int32 = 0
    var size = MemoryLayout<Int32>.size
    XCTAssertEqual(sysctlbyname("kern.maxfilesperproc", &kernelCeiling, &size, nil, 0), 0)
    var limit = rlimit()
    XCTAssertEqual(getrlimit(RLIMIT_NOFILE, &limit), 0)
    let expected = Int32(min(limit.rlim_cur, rlim_t(kernelCeiling)))
    XCTAssertEqual(PTYSession.inheritedDescriptorCloseLimit(), expected)
    XCTAssertGreaterThan(expected, STDERR_FILENO)
  }

  /// Other spawners in the app (Foundation `Process`, git runners, raw `posix_spawn`) do not close
  /// fds for us, so the master itself must be close-on-exec — and still usable by the parent.
  func testMasterIsCloseOnExecAndStillUsable() throws {
    for mechanism in [SpawnMechanism.forkptyControllingTerminal, .posixSpawnSessionOnly] {
      let session = PTYSession(
        configuration: .init(harnessPath: "/bin/echo", arguments: ["alive"], mechanism: mechanism))
      try session.start()
      let flags = fcntl(session.masterFileDescriptorForTesting, F_GETFD)
      XCTAssertNotEqual(flags & FD_CLOEXEC, 0, "\(mechanism): master lacks FD_CLOEXEC")
      var output = Data()
      _ = try session.readAll(sink: { output.append($0.bytes) })
      XCTAssertTrue(String(decoding: output, as: UTF8.self).contains("alive"), "\(mechanism)")
    }
  }
}
