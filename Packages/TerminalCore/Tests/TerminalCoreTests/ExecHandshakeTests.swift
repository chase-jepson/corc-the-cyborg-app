import Darwin
import Foundation
import XCTest

@testable import TerminalCore

/// `start()` must record the identity of the harness it exec'd — never the forked copy of the test
/// process. Under load the child's fd-close loop outran a 500 ms poll, identity recorded the xctest
/// binary, and teardown later refused the real leader as a stranger (1 close in 6 leaked it).
final class ExecHandshakeTests: XCTestCase {
  func testStartRecordsTheExecdHarnessEvenWhenTheChildClosesManyDescriptors() throws {
    // The child closes every fd number below the soft limit before it execs: raise the limit to the
    // kernel's ceiling so that loop is long (~245k closes) and the fork→exec window is wide.
    var original = rlimit()
    XCTAssertEqual(getrlimit(RLIMIT_NOFILE, &original), 0)
    defer { var restore = original; _ = setrlimit(RLIMIT_NOFILE, &restore) }
    var kernelCeiling: Int32 = 0
    var size = MemoryLayout<Int32>.size
    XCTAssertEqual(sysctlbyname("kern.maxfilesperproc", &kernelCeiling, &size, nil, 0), 0)
    var raised = original
    raised.rlim_cur = min(original.rlim_max, rlim_t(kernelCeiling))
    _ = setrlimit(RLIMIT_NOFILE, &raised)
    XCTAssertGreaterThan(PTYSession.inheritedDescriptorCloseLimit(), 100_000, "the close loop is long")

    let session = PTYSession(configuration: .init(harnessPath: "/bin/sleep", arguments: ["5"]))
    try session.start()
    defer { _ = try? session.terminate() }

    var harness = stat()
    XCTAssertEqual(stat("/bin/sleep", &harness), 0)
    let identity = session.execIdentity(waitingUpTo: 5)
    XCTAssertEqual(identity?.executableFileID, UInt64(harness.st_ino))
    XCTAssertEqual(identity?.pid, session.childPID)
  }

  /// Sessions launch on the main thread: `start()` must return once the child is forked, not wait for
  /// its exec (the fd-close loop took 0.35–1.3 s under load). The child is held before exec here, so a
  /// `start()` that waits for the exec would block for the whole 10 s handshake bound.
  func testStartReturnsBeforeTheChildExecsAndPublishesTheIdentityAfter() throws {
    var hold: [Int32] = [-1, -1]
    XCTAssertEqual(pipe(&hold), 0)
    for fd in hold { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
    var configuration = PTYSession.Configuration(harnessPath: "/bin/sleep", arguments: ["5"])
    configuration.holdBeforeExecForTesting = hold[0]
    let session = PTYSession(configuration: configuration)
    defer {
      close(hold[1])  // releases a child still held (a failed test), so it execs and can be stopped
      _ = try? session.terminate()
      close(hold[0])
    }

    let started = Date()
    try session.start()
    XCTAssertLessThan(Date().timeIntervalSince(started), 1, "start() waited for the exec")
    XCTAssertNil(session.execIdentity(waitingUpTo: 0.2), "no identity before the child execs")

    var release: UInt8 = 1
    XCTAssertEqual(write(hold[1], &release, 1), 1)
    var harness = stat()
    XCTAssertEqual(stat("/bin/sleep", &harness), 0)
    XCTAssertEqual(session.execIdentity(waitingUpTo: 5)?.executableFileID, UInt64(harness.st_ino))
  }

  /// The waiter used to give up after 10 s and publish the identity it could read then: the forked
  /// copy of the test process. Held past that old timeout, the child must still be identified only once
  /// it execs — and teardown anchored on that identity must end it (not refuse it as a stranger).
  func testAChildHeldPastTheOldTimeoutIsIdentifiedOnlyAfterItsExec() throws {
    var hold: [Int32] = [-1, -1]
    XCTAssertEqual(pipe(&hold), 0)
    for fd in hold { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
    var configuration = PTYSession.Configuration(harnessPath: "/bin/sleep", arguments: ["30"])
    configuration.holdBeforeExecForTesting = hold[0]
    let session = PTYSession(configuration: configuration)
    defer {
      close(hold[1])  // releases a still-held child (a failed test), so it can be stopped
      _ = try? session.terminate()
      close(hold[0])
    }
    try session.start()
    Thread.detachNewThread { _ = try? session.readAll(sink: { _ in }) }

    Thread.sleep(forTimeInterval: 10.5)  // past the old 10 s handshake timeout
    XCTAssertNil(session.execIdentity(waitingUpTo: 0), "nothing published while the child is held")

    var release: UInt8 = 1
    XCTAssertEqual(write(hold[1], &release, 1), 1)
    let identity = try XCTUnwrap(session.execIdentity(waitingUpTo: 5))
    var harness = stat()
    XCTAssertEqual(stat("/bin/sleep", &harness), 0)
    XCTAssertEqual(identity.executableFileID, UInt64(harness.st_ino), "the exec'd image, not the forked copy")

    let report = ProcessTreeController(sessionID: session.sessionID, leaderIdentity: identity).stop()
    XCTAssertEqual(report.refusals, [])
    XCTAssertTrue(report.terminated.contains { $0.identity.pid == session.childPID }, "\(report)")
  }

  func testStartStillReturnsWhenTheExecFails() throws {
    let session = PTYSession(configuration: .init(harnessPath: "/nonexistent/harness", arguments: []))
    let started = Date()
    try session.start()
    XCTAssertLessThan(Date().timeIntervalSince(started), 5, "a failed exec ends the wait at once")
    _ = try? session.terminate()
  }
}
