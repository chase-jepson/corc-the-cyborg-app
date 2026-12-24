import AgentStateCore
import Darwin
import Foundation
import XCTest

@testable import AgentBridgeCore

/// One `O_APPEND` write, no lock, plain files only (plan §3.3 #1, A4 addendum, I24).
final class SpoolAppenderTests: XCTestCase {
  private var scratch: Scratch!

  override func setUpWithError() throws {
    scratch = try Scratch()
  }

  override func tearDown() {
    scratch?.remove()
    super.tearDown()
  }

  func testAppendsLinesToANewOrExistingFile() throws {
    let file = scratch.file("signals.jsonl")
    XCTAssertEqual(SpoolAppender.append(Data("{\"n\":1}\n".utf8), to: file.path), .appended)
    XCTAssertEqual(SpoolAppender.append(Data("{\"n\":2}\n".utf8), to: file.path), .appended)
    XCTAssertEqual(lines(of: file), [#"{"n":1}"#, #"{"n":2}"#])
    var info = stat()
    XCTAssertEqual(lstat(file.path, &info), 0)
    XCTAssertEqual(info.st_mode & 0o077, 0, "the spool is 0600 or narrower")
  }

  /// ⟲ The hook never waits on a lock: with another holder's exclusive `flock` on the spool file and
  /// on the agent's writer lock, the append still lands at once.
  func testAnAppendNeverWaitsOnALock() throws {
    let layout = try makeDataRoot(in: scratch)
    let spool = layout.signalsFile(TestAgents.a.agentID)
    FileManager.default.createFile(atPath: spool.path, contents: nil)
    let spoolLock = open(spool.path, O_RDONLY)
    defer { close(spoolLock) }
    XCTAssertEqual(flock(spoolLock, LOCK_EX | LOCK_NB), 0)
    let writer = try XCTUnwrap(try WriterLock.tryAcquire(layout.agentLockFile(TestAgents.a.agentID)))
    defer { writer.release() }

    let appended = DispatchSemaphore(value: 0)
    let outcome = OutcomeBox()
    Thread.detachNewThread {
      outcome.value = SpoolAppender.append(Data("{}\n".utf8), to: spool.path)
      appended.signal()
    }
    XCTAssertEqual(appended.wait(timeout: .now() + 1), .success, "the append waited on a lock")
    XCTAssertEqual(outcome.value, .appended)
    XCTAssertEqual(lines(of: spool), ["{}"])
  }

  func testOnlyOneLineUnderTheCapIsAppended() {
    let file = scratch.file("signals.jsonl").path
    XCTAssertEqual(SpoolAppender.append(Data(), to: file), .notOneLine)
    XCTAssertEqual(SpoolAppender.append(Data("{}".utf8), to: file), .notOneLine)
    XCTAssertEqual(SpoolAppender.append(Data("{}\n{}\n".utf8), to: file), .notOneLine)
    XCTAssertEqual(SpoolAppender.append(Data(repeating: 0x61, count: 4096) + Data("\n".utf8), to: file), .notOneLine)
    XCTAssertEqual(SpoolAppender.append(Data(repeating: 0x61, count: 4095) + Data("\n".utf8), to: file), .appended)
  }

  func testALinkOrAFolderAtThePathIsLeftAlone() throws {
    let target = scratch.file("elsewhere")
    FileManager.default.createFile(atPath: target.path, contents: Data("keep\n".utf8))
    let link = scratch.file("signals.jsonl")
    XCTAssertEqual(symlink(target.path, link.path), 0)
    XCTAssertEqual(SpoolAppender.append(Data("{}\n".utf8), to: link.path), .openFailed(ELOOP))
    XCTAssertEqual(lines(of: target), ["keep"])

    let folder = try scratch.folder("folder.jsonl")
    if case .appended = SpoolAppender.append(Data("{}\n".utf8), to: folder.path) { XCTFail("appended to a folder") }
  }

  /// A missing agent folder is not made: the app makes it at launch.
  func testAMissingFolderDropsTheLine() {
    let path = scratch.file("agents/none/signals.jsonl").path
    XCTAssertEqual(SpoolAppender.append(Data("{}\n".utf8), to: path), .openFailed(ENOENT))
    XCTAssertFalse(FileManager.default.fileExists(atPath: scratch.file("agents").path))
  }

  /// Many concurrent appenders never interleave inside a line.
  func testConcurrentAppendsStayWholeLines() throws {
    let file = scratch.file("signals.jsonl").path
    let line = Data(("{\"pad\":\"" + String(repeating: "x", count: 3000) + "\"}\n").utf8)
    DispatchQueue.concurrentPerform(iterations: 64) { _ in _ = SpoolAppender.append(line, to: file) }
    let written = lines(of: URL(fileURLWithPath: file))
    XCTAssertEqual(written.count, 64)
    XCTAssertTrue(written.allSatisfy { $0.utf8.count == line.count - 1 })
  }
}

private final class OutcomeBox: @unchecked Sendable {
  var value: SpoolAppender.Outcome?
}
