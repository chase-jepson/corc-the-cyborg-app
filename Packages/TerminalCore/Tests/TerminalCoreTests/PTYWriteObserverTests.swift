import Darwin
import Foundation
import XCTest

@testable import TerminalCore

/// lane-prec (Debug builds only): the PTY tap's write observer hears every byte that goes into the PTY, from
/// both write calls, in write order — and the part of a write that timed out.
final class PTYWriteObserverTests: XCTestCase {
  private var sessions: [PTYSession] = []

  override func tearDown() {
    for session in sessions { _ = try? session.terminate(gracePeriod: 0.1) }
    sessions = []
    super.tearDown()
  }

  private func start(_ script: String) throws -> PTYSession {
    let session = PTYSession(configuration: .init(harnessPath: "/bin/sh", arguments: ["-c", script]))
    try session.start()
    sessions.append(session)
    Thread.detachNewThread { _ = try? session.readAll(sink: { _ in }) }
    return session
  }

  private final class Heard: @unchecked Sendable {
    private let lock = NSLock()
    private var writes: [(Data, PTYSession.WritePath)] = []

    func add(_ data: Data, _ path: PTYSession.WritePath) { lock.withLock { writes.append((data, path)) } }
    var all: [(Data, PTYSession.WritePath)] { lock.withLock { writes } }
  }

  /// ⟲ A key, a bounded paste and an Enter: heard in order, whole, each with its call; after the observer
  /// is taken away, nothing more is heard and writes still go in.
  func testEveryWriteIsHeardInOrderWithItsPath() throws {
    let session = try start("stty raw -echo; cat > /dev/null")
    usleep(200_000)
    let heard = Heard()
    session.setWriteObserver { heard.add($0, $1) }
    let paste = Data("\u{1B}[200~Corc message 1 from x\u{1B}[201~".utf8)
    try session.write(Data("k".utf8))
    try session.write(paste, within: 5)
    try session.write(Data([0x0D]), within: 5)
    XCTAssertEqual(heard.all.map(\.0), [Data("k".utf8), paste, Data([0x0D])])
    XCTAssertEqual(heard.all.map(\.1), [.plain, .bounded, .bounded])
    session.setWriteObserver(nil)
    try session.write(Data("after".utf8))
    XCTAssertEqual(heard.all.count, 3)
  }

  /// ⟲ A bounded write to a child that never reads gives up at its deadline: the observer hears the part
  /// that went in, and only that.
  func testThePartOfATimedOutWriteIsHeard() throws {
    let session = try start("sleep 20")
    usleep(200_000)
    let heard = Heard()
    session.setWriteObserver { heard.add($0, $1) }
    let big = Data(repeating: 0x61, count: 64 * 1024)
    do {
      try session.write(big, within: 0.3)
      XCTFail("the write did not time out")
    } catch PTYSessionError.writeTimedOut(let written) {
      XCTAssertGreaterThan(written, 0)
      XCTAssertEqual(heard.all.map(\.0), [big.prefix(written)])
      XCTAssertEqual(heard.all.first?.1, .bounded)
    }
  }

  /// ⟲ A plain write to a child that exits with the write part way fails with `writeFailed`: the observer
  /// hears the part that went in, and only that.
  func testThePartOfAFailedWriteIsHeard() throws {
    let session = try start("sleep 0.5")
    usleep(100_000)
    let heard = Heard()
    session.setWriteObserver { heard.add($0, $1) }
    let big = Data(repeating: 0x61, count: 256 * 1024)
    do {
      try session.write(big)
      XCTFail("the write did not fail")
    } catch PTYSessionError.writeFailed {
      XCTAssertEqual(heard.all.count, 1)
      let part = try XCTUnwrap(heard.all.first)
      XCTAssertGreaterThan(part.0.count, 0)
      XCTAssertLessThan(part.0.count, big.count)
      XCTAssertEqual(part.0, big.prefix(part.0.count))
      XCTAssertEqual(part.1, .plain)
    }
  }
}
