import Foundation
import PlaybookCore
import XCTest

@testable import PlaybookRunner

/// A second process that takes the scheduler `flock` and holds it until its stdin closes — a stand-in
/// for another CommandOS (a Debug build) sharing the data folder.
final class OtherCommandOS {
  private let process = Process()
  private let input = Pipe()
  private let output = Pipe()

  /// Starts it; returns once it reports whether it got the lock ("locked" / "busy").
  init(lockFile: URL) throws {
    let script = #"""
      use Fcntl qw(:flock); $| = 1;
      open(my $f, ">>", $ARGV[0]) or die;
      if (flock($f, LOCK_EX | LOCK_NB)) { print "locked\n"; <STDIN>; exit 0 } else { print "busy\n"; exit 3 }
      """#
    process.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
    process.arguments = ["-e", script, lockFile.path]
    process.standardInput = input
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    try process.run()
  }

  /// The first line it printed, waited for at most 10 s.
  func answer() -> String? {
    let line = Box<String>()
    let done = DispatchSemaphore(value: 0)
    let reader = output.fileHandleForReading
    Thread.detachNewThread {
      var data = Data()
      while !data.contains(0x0A) {
        let chunk = reader.availableData
        if chunk.isEmpty { break }
        data.append(chunk)
      }
      line.set(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
      done.signal()
    }
    guard done.wait(timeout: .now() + 10) == .success else { return nil }
    return line.value
  }

  /// Lets go of the lock and exits; waited for at most 10 s.
  func quit() {
    try? input.fileHandleForWriting.close()
    let deadline = Date().addingTimeInterval(10)
    while process.isRunning, Date() < deadline { usleep(10_000) }
    if process.isRunning { process.terminate() }
  }

  var pid: Int32 { process.processIdentifier }
  var exitStatus: Int32? { process.isRunning ? nil : process.terminationStatus }
}

/// PB2b issue 5 (plan §3.10, A7): one scheduler across processes.
final class SchedulerLockTests: XCTestCase {
  private var scratch: PB2bScratch!
  private var folder: PlaybookDataFolder!
  private var other: OtherCommandOS?

  override func setUpWithError() throws {
    scratch = try PB2bScratch()
    folder = PlaybookDataFolder(dataFolder: scratch.url("CommandOS"))
  }

  override func tearDownWithError() throws {
    other?.quit()
    scratch?.remove()
  }

  /// ⟲ While another process holds the lock, this one gets no handle — and with no handle it can
  /// write no state, so it can take no slot. Once the other lets go, the lock is free.
  func testASecondProcessCannotTakeASlotWhileTheFirstHoldsTheLock() throws {
    try folder.makeFolders(upTo: folder.url)
    let holder = try OtherCommandOS(lockFile: folder.lockFile)
    other = holder
    XCTAssertEqual(holder.answer(), "locked")

    XCTAssertNil(try SchedulerLock.tryAcquire(in: folder))

    holder.quit()
    let lock = try XCTUnwrap(try SchedulerLock.tryAcquire(in: folder))
    let key = PlaybookKey(repository: "/private/tmp/commandos-test/repo", projectSubpath: "", id: "docs")
    let slot = Date(timeIntervalSince1970: 1_000)
    try PlaybookStateStore(folder: folder).update(holding: lock) { states in
      states.setting(PlaybookRecord(mode: .on).takingSlot(slot, runID: "r", dayKey: "d"), for: key)
    }
    XCTAssertEqual(PlaybookStateStore(folder: folder).read().states?.record(for: key)?.watermark, slot)
    lock.release()
  }

  /// ⟲ While this process holds the lock, another process cannot take it; after release it can.
  func testAnotherProcessCannotTakeTheLockWeHold() throws {
    let lock = try XCTUnwrap(try SchedulerLock.tryAcquire(in: folder))
    let refused = try OtherCommandOS(lockFile: folder.lockFile)
    XCTAssertEqual(refused.answer(), "busy")
    refused.quit()

    lock.release()
    let taker = try OtherCommandOS(lockFile: folder.lockFile)
    other = taker
    XCTAssertEqual(taker.answer(), "locked")
  }

  /// One holder per process too: a second handle in the same process is refused.
  func testOneHolderPerProcess() throws {
    let lock = try XCTUnwrap(try SchedulerLock.tryAcquire(in: folder))
    XCTAssertNil(try SchedulerLock.tryAcquire(in: folder))
    lock.release()
    XCTAssertNotNil(try SchedulerLock.tryAcquire(in: folder))
  }
}
