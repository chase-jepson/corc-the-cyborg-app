import XCTest
import TerminalCore

/// Offline smoke test over the extracted ProcessIdentity — confirms TerminalCore builds/links and its
/// fail-closed signal-authorization logic survived the byte-identical extraction. Pure: no PTY, no
/// process spawning.
final class ProcessIdentityTests: XCTestCase {
  func testAuthorizesIgnoresProcessGroupButRequiresStartTimeAndFileID() {
    let recorded = ProcessIdentity(pid: 42, processGroupID: 42, startTimeNanoseconds: 1000, executableFileID: 7)

    // A setsid() escapee legitimately changes its pgid — still authorized (pgid is excluded from the match).
    let sameTripleNewPgid = ProcessIdentity(pid: 42, processGroupID: 99, startTimeNanoseconds: 1000, executableFileID: 7)
    XCTAssertTrue(recorded.authorizesSignal(matching: sameTripleNewPgid))

    // pid reuse: a different process now holds the pid (different start time) — refused, fail closed.
    let differentStart = ProcessIdentity(pid: 42, processGroupID: 42, startTimeNanoseconds: 2000, executableFileID: 7)
    XCTAssertFalse(recorded.authorizesSignal(matching: differentStart))

    // recycled pid running a different binary (different executable inode) — refused.
    let differentFile = ProcessIdentity(pid: 42, processGroupID: 42, startTimeNanoseconds: 1000, executableFileID: 8)
    XCTAssertFalse(recorded.authorizesSignal(matching: differentFile))
  }

  /// An update deleted the running binary: pid + start time bind alone, from either side.
  func testAnUnreadableExecutableBindsOnPidAndStartTime() {
    let recorded = ProcessIdentity(pid: 42, processGroupID: 42, startTimeNanoseconds: 1000, executableFileID: 7)
    let unreadable = ProcessIdentity.unreadableExecutableFileID
    let deletedBinary = ProcessIdentity(
      pid: 42, processGroupID: 42, startTimeNanoseconds: 1000, executableFileID: unreadable)
    XCTAssertTrue(recorded.authorizesSignal(matching: deletedBinary))
    XCTAssertTrue(deletedBinary.authorizesSignal(matching: recorded))

    // Still never a recycled pid.
    let recycled = ProcessIdentity(pid: 42, processGroupID: 42, startTimeNanoseconds: 2000, executableFileID: unreadable)
    XCTAssertFalse(recorded.authorizesSignal(matching: recycled))
  }

  func testTheSameProcessIsPidAndStartTime() {
    let recorded = ProcessIdentity(pid: 42, processGroupID: 42, startTimeNanoseconds: 1000, executableFileID: 7)
    let execd = ProcessIdentity(pid: 42, processGroupID: 42, startTimeNanoseconds: 1000, executableFileID: 8)
    XCTAssertTrue(recorded.isSameProcess(as: execd))
    XCTAssertFalse(recorded.isSameProcess(
      as: ProcessIdentity(pid: 42, processGroupID: 42, startTimeNanoseconds: 2000, executableFileID: 7)))
    XCTAssertFalse(recorded.isSameProcess(
      as: ProcessIdentity(pid: 43, processGroupID: 42, startTimeNanoseconds: 1000, executableFileID: 7)))
  }
}
