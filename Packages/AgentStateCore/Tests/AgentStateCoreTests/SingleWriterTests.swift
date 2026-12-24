import Darwin
import Foundation
import XCTest

@testable import AgentStateCore

/// S0 #3, Review Focus 5, A14: two CommandOS processes share the data folder (the installed app and a
/// Debug build). One writes each agent journal and holds the bridge; the other reads and says so. The
/// second process is the real `journal-probe` helper, run with a bounded wait.
final class SingleWriterTests: XCTestCase {
  private var scratch: Scratch!
  private var others: [SecondProcess] = []
  private var opened: [FileEventJournal] = []
  private var claims: [BridgeSocketClaim] = []
  /// Processes a second process started and left behind (`hold-spawn-exit`); ended in tearDown.
  private var children: [Int32] = []
  private let stream = JournalStream.lineage

  override func setUpWithError() throws {
    scratch = try Scratch()
    XCTAssertTrue(FileManager.default.isExecutableFile(atPath: SecondProcess.probeURL.path), SecondProcess.probeURL.path)
  }

  override func tearDown() {
    others.forEach { $0.quit() }
    children.forEach { kill($0, SIGKILL) }
    XCTAssertFalse(others.contains(where: \.isRunning), "a second process was left running")
    opened.forEach { $0.close() }
    claims.forEach { $0.release() }
    scratch?.remove()
    super.tearDown()
  }

  private var folder: URL { scratch.folder("journal") }
  private var lockFile: URL { scratch.file("agent.lock") }

  private func start(_ arguments: [String]) throws -> SecondProcess {
    let other = try SecondProcess(arguments)
    others.append(other)
    return other
  }

  private func open() throws -> FileEventJournal {
    let journal = try FileEventJournal.open(folder: folder, lockFile: lockFile)
    opened.append(journal)
    return journal
  }

  /// ⟲ While this process writes the journal, a second process opens it read-only, cannot append,
  /// and still reads what is there. The file is unchanged.
  func testASecondProcessGetsReadOnlyAndCannotAppend() throws {
    let journal = try open()
    XCTAssertEqual(journal.access, .writer)
    try journal.appendNow(stream: stream, expectedRevision: 0, commandID: UUID(), events: [bytes("ours")])
    let before = try Data(contentsOf: journal.fileURL(of: stream))

    let other = try start(["append", folder.path, lockFile.path, stream.name])
    XCTAssertEqual(other.lines(3), ["access=read-only", "append=refused read-only", "head=1"])
    XCTAssertEqual(other.waitForExit(), 0)
    XCTAssertEqual(try Data(contentsOf: journal.fileURL(of: stream)), before)
  }

  /// ⟲ While another process writes, this one is read-only; once it lets go, this one writes.
  func testWhileAnotherProcessWritesThisOneOnlyReads() throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let other = try start(["hold", folder.path, lockFile.path])
    XCTAssertEqual(other.lines(1), ["access=writer"])

    let journal = try open()
    XCTAssertEqual(journal.access, .readOnly(.anotherWriter))
    XCTAssertThrowsError(try journal.appendNow(stream: stream, expectedRevision: 0, commandID: UUID(), events: [bytes("x")])) {
      XCTAssertEqual($0 as? JournalError, .readOnly(.anotherWriter))
    }
    XCTAssertFalse(FileManager.default.fileExists(atPath: journal.fileURL(of: stream).path))

    other.quit()
    XCTAssertEqual(try open().access, .writer)
  }

  /// A writer that dies leaves no stuck lock: the kernel drops it.
  func testAKilledWriterLeavesNoStuckLock() throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let other = try start(["hold", folder.path, lockFile.path])
    XCTAssertEqual(other.lines(1), ["access=writer"])
    other.kill9()
    XCTAssertEqual(try open().access, .writer)
  }

  /// ⟲ The lock's descriptor is close-on-exec: a process the holder started does not inherit it, so a
  /// holder that dies without unlocking (a crash) leaves the lock free while that process lives on.
  func testAHolderThatDiesLeavesNoLockWithTheProcessesItStarted() throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let other = try start(["hold-spawn-exit", folder.path, lockFile.path])
    let lines = try XCTUnwrap(other.lines(2))
    XCTAssertEqual(lines.first, "access=writer")
    let child = try XCTUnwrap(lines.last.flatMap { Int32($0.replacingOccurrences(of: "child=", with: "")) })
    children.append(child)
    XCTAssertEqual(other.waitForExit(), 0)
    XCTAssertEqual(kill(child, 0), 0, "the process it started must still be running")

    XCTAssertEqual(try open().access, .writer)
  }

  /// ⟲ A14: while another CommandOS holds the bridge, this one gets no claim and leaves the socket
  /// alone; once the other lets go, this one can claim it.
  func testWhileAnotherProcessHoldsTheBridgeThisOneGetsNoClaim() throws {
    let layout = try AgentDataLayout(dataFolder: scratch.folder("data"))
    let other = try start(["hold-bridge", layout.dataFolder.path])
    XCTAssertEqual(other.lines(1), ["claim=held"])

    XCTAssertNil(try layout.claimBridgeSocket())

    other.quit()
    let claim = try XCTUnwrap(try layout.claimBridgeSocket())
    claims.append(claim)
    XCTAssertTrue(claim.isHeld)
  }

  /// ⟲ And the other way round: while this process holds the bridge, a second one is refused.
  func testWhileThisProcessHoldsTheBridgeASecondOneIsRefused() throws {
    let layout = try AgentDataLayout(dataFolder: scratch.folder("data"))
    let claim = try XCTUnwrap(try layout.claimBridgeSocket())
    claims.append(claim)

    let other = try start(["hold-bridge", layout.dataFolder.path])
    XCTAssertEqual(other.lines(1), ["claim=busy"])
  }
}
