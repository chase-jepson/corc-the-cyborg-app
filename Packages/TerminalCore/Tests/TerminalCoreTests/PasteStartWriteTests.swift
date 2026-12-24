import Darwin
import Foundation
import XCTest

@testable import TerminalCore

/// V1h delta 3 (Claude Code 2.1.295, `docs/evidence/v1-headless-claude-2026-10-08.md` V4): a write the
/// kernel cut right after `ESC` or `ESC[` of a paste's start marker, with the rest 53 ms or more later,
/// lost the paste's first ~2 KB — Claude took the lone `ESC` as the Escape key. The kernel cuts a write
/// where the child's input queue (about 1 KB) runs out of room, so the start marker always begins a write
/// call of its own, into an empty queue. The reader is a Perl `sysread` logger that falls asleep first
/// (no CLI); every wait is bounded.
final class PasteStartWriteTests: XCTestCase {
  private var sessions: [PTYSession] = []
  private var folder: URL!

  override func setUpWithError() throws {
    folder = URL(fileURLWithPath: "/private/tmp").appendingPathComponent("commandos-cl1-paste-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  override func tearDown() {
    for session in sessions { _ = try? session.terminate(gracePeriod: 0.1) }
    sessions = []
    try? FileManager.default.removeItem(at: folder)
    super.tearDown()
  }

  /// Sleeps `nap` seconds, then reads stdin raw until `total` bytes came, logging each read's length and
  /// its first and last bytes (hex), with `pause` seconds between reads.
  private static let reader = #"""
    use strict; use warnings; use Time::HiRes qw(sleep);
    my ($total, $log, $nap, $pause) = @ARGV;
    system("stty raw -echo");
    open(my $out, '>', $log) or die "log: $!";
    sleep($nap);
    my $got = 0;
    while ($got < $total) {
      my $n = sysread(STDIN, my $chunk, 65536);
      last unless $n;
      $got += $n;
      printf $out "%d %s %s\n", $n, unpack("H*", substr($chunk, 0, 6)), unpack("H*", substr($chunk, -2));
      sleep($pause);
    }
    close $out;
    print "DONE";
    sleep 1;
    """#

  private final class Output: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes = Data()

    func append(_ data: Data) { lock.withLock { bytes.append(data) } }
    var text: String { lock.withLock { String(decoding: bytes, as: UTF8.self) } }
  }

  private func startReader(expecting total: Int, nap: Double, pause: Double) throws -> (PTYSession, URL, Output) {
    let script = folder.appendingPathComponent("reader.pl")
    try Data(Self.reader.utf8).write(to: script)
    let log = folder.appendingPathComponent("reads-\(UUID().uuidString).log")
    let session = PTYSession(
      configuration: .init(harnessPath: "/usr/bin/perl", arguments: [script.path, "\(total)", log.path, "\(nap)", "\(pause)"]))
    try session.start()
    sessions.append(session)
    let output = Output()
    Thread.detachNewThread { _ = try? session.readAll(sink: { output.append($0.bytes) }) }
    usleep(300_000)  // stty raw is in place, the reader asleep
    return (session, log, output)
  }

  private func reads(_ log: URL, output: Output) throws -> [(length: Int, head: String, tail: String)] {
    let deadline = Date().addingTimeInterval(15)
    while Date() < deadline, !output.text.contains("DONE") { usleep(10_000) }
    XCTAssertTrue(output.text.contains("DONE"), "the reader never got every byte")
    return try String(contentsOf: log, encoding: .utf8).split(separator: "\n").map { line in
      let parts = line.split(separator: " ").map(String.init)
      return (Int(parts[0]) ?? 0, parts.count > 1 ? parts[1] : "", parts.count > 2 ? parts[2] : "")
    }
  }

  /// How many bytes a raw-mode PTY's input queue holds on this Mac (about 1 KB): written until full.
  private func inputQueueCapacity() throws -> Int {
    var master: Int32 = -1
    var slave: Int32 = -1
    XCTAssertEqual(openpty(&master, &slave, nil, nil, nil), 0)
    defer {
      close(master)
      close(slave)
    }
    var mode = termios()
    tcgetattr(slave, &mode)
    cfmakeraw(&mode)
    tcsetattr(slave, TCSANOW, &mode)
    _ = fcntl(master, F_SETFL, fcntl(master, F_GETFL) | O_NONBLOCK)
    let chunk = [UInt8](repeating: 0x62, count: 64)
    var total = 0
    while true {
      let written = chunk.withUnsafeBytes { Darwin.write(master, $0.baseAddress, $0.count) }
      guard written > 0 else { break }
      total += written
    }
    return total
  }

  private static let pasteStart = Data("\u{1B}[200~".utf8)
  private static let pasteEnd = Data("\u{1B}[201~".utf8)

  /// ⟲ The queue holds all but 2 bytes when a paste starts: its start marker still reaches the reader
  /// whole, at the start of a read — never `ESC` or `ESC[` at the end of one, the rest after a gap.
  func testAPasteStartsWholeWhenTheQueueIsNearlyFull() throws {
    let capacity = try inputQueueCapacity()
    XCTAssertGreaterThan(capacity, 64)
    let filler = Data(repeating: 0x62, count: capacity - 2)
    let paste = Self.pasteStart + Data(repeating: 0x61, count: 288) + Self.pasteEnd
    let (session, log, output) = try startReader(expecting: filler.count + paste.count, nap: 0.6, pause: 0.2)

    try session.write(filler, within: 2)
    try session.write(paste, within: 5)

    let reads = try reads(log, output: output)
    XCTAssertFalse(reads.contains { $0.tail.hasSuffix("1b") || $0.tail == "1b5b" }, "the start marker was cut: \(reads)")
    XCTAssertTrue(reads.contains { $0.head == "1b5b3230307e" }, "no read starts with the whole marker: \(reads)")
  }

  /// Says yes once.
  private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var isSpent = false

    func claim() -> Bool { lock.withLock { defer { isSpent = true }; return !isSpent } }
  }

  /// ⟲ review-cl1b LOW-c: a write that lands after the paste found the queue empty but before it took the
  /// write lock — here one that leaves 2 bytes free — sends the paste back to waiting. Its start marker
  /// still reaches the reader whole, at the start of a read.
  func testAWriteBeforeThePasteTakesTheLockSendsItBackToWaiting() throws {
    let capacity = try inputQueueCapacity()
    let filler = Data(repeating: 0x62, count: capacity - 2)
    let paste = Self.pasteStart + Data(repeating: 0x61, count: 288) + Self.pasteEnd
    let (session, log, output) = try startReader(expecting: filler.count + paste.count, nap: 0.6, pause: 0.2)
    let once = Once()
    session.setAfterEmptyInputWaitForTesting { [session] in
      if once.claim() { try? session.write(filler) }
    }

    try session.write(paste, within: 5)
    session.setAfterEmptyInputWaitForTesting(nil)

    let reads = try reads(log, output: output)
    XCTAssertFalse(reads.contains { $0.tail.hasSuffix("1b") || $0.tail == "1b5b" }, "the start marker was cut: \(reads)")
    XCTAssertTrue(reads.contains { $0.head == "1b5b3230307e" }, "no read starts with the whole marker: \(reads)")
  }

  /// A child that reads nothing: whatever is written stays queued.
  private func startSleeper() throws -> PTYSession {
    let session = PTYSession(configuration: .init(harnessPath: "/bin/sh", arguments: ["-c", "stty raw -echo; sleep 20"]))
    try session.start()
    sessions.append(session)
    Thread.detachNewThread { _ = try? session.readAll(sink: { _ in }) }
    usleep(300_000)
    return session
  }

  /// How long a write the owner makes takes at most: one `write` call into a queue with room. Before
  /// review-cl1b LOW-4 it waited up to 0.5 s for the queue to empty, or for as long as an automation
  /// write held the write lock waiting for it (its whole deadline).
  private static let ownerWriteBudget: TimeInterval = 0.2

  /// ⟲ With a deadline, a child that never reads what is queued gets nothing of the paste: the write
  /// gives up at its deadline with nothing written.
  func testAPasteIntoAQueueThatNeverEmptiesWaitsBounded() throws {
    let session = try startSleeper()
    try session.write(Data("queued".utf8))
    let paste = Self.pasteStart + Data("hi".utf8) + Self.pasteEnd

    let started = Date()
    XCTAssertThrowsError(try session.write(paste, within: 0.3)) { error in
      guard case PTYSessionError.writeTimedOut(let written) = error else { return XCTFail("\(error)") }
      XCTAssertEqual(written, 0)
    }
    XCTAssertLessThan(Date().timeIntervalSince(started), 2)
  }

  /// ⟲ review-cl1b LOW-4: the owner's own paste (no deadline) never waits for the queue to empty — only
  /// CommandOS's pastes do — so a child that is slow to read never holds the owner's keys on the main
  /// thread.
  func testTheOwnersPasteNeverWaitsForTheQueue() throws {
    let session = try startSleeper()
    try session.write(Data("queued".utf8))
    let paste = Self.pasteStart + Data("hi".utf8) + Self.pasteEnd

    let started = Date()
    try session.write(paste)
    XCTAssertLessThan(Date().timeIntervalSince(started), Self.ownerWriteBudget)
  }

  /// ⟲ review-cl1b LOW-4: while CommandOS's paste waits for the queue to empty, the owner's keys still go
  /// in at once: that wait never holds the session's write lock. The paste then gives up at its deadline
  /// with nothing of it written.
  func testTheOwnersKeysNeverWaitBehindAPasteWaitingForTheQueue() throws {
    let session = try startSleeper()
    try session.write(Data("queued".utf8))
    let paste = Self.pasteStart + Data("hi".utf8) + Self.pasteEnd
    let pasteEnded = expectation(description: "the paste gave up")
    Thread.detachNewThread {
      do {
        try session.write(paste, within: 2)
      } catch PTYSessionError.writeTimedOut(let written) {
        XCTAssertEqual(written, 0)
      } catch {
        XCTFail("\(error)")
      }
      pasteEnded.fulfill()
    }
    usleep(200_000)  // the paste is waiting for the queue

    let keyWritten = expectation(description: "the key went in")
    let started = Date()
    Thread.detachNewThread {
      try? session.write(Data("k".utf8))
      keyWritten.fulfill()
    }
    wait(for: [keyWritten], timeout: 4)
    XCTAssertLessThan(Date().timeIntervalSince(started), Self.ownerWriteBudget, "the owner's key waited behind the paste")
    wait(for: [pasteEnded], timeout: 4)
  }

  /// The places a paste starts: each one, in order, and none in plain bytes.
  func testPasteStartsAreFound() {
    let bytes = Data("a".utf8) + Self.pasteStart + Data("b".utf8) + Self.pasteEnd + Self.pasteStart + Data("\u{1B}[".utf8)
    let offsets = bytes.withUnsafeBytes { PTYSession.pasteStartOffsets(in: $0) }
    XCTAssertEqual(offsets, [1, 14])
    XCTAssertEqual(Data("plain".utf8).withUnsafeBytes { PTYSession.pasteStartOffsets(in: $0) }, [])
  }
}
