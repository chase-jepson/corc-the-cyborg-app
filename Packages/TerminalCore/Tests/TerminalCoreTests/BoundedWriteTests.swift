import Darwin
import Foundation
import XCTest

@testable import TerminalCore

/// review-i1b B1, B12: automation's writes are bounded and never interleave with another write.
final class BoundedWriteTests: XCTestCase {
  private var sessions: [PTYSession] = []

  override func tearDown() {
    for session in sessions { _ = try? session.terminate(gracePeriod: 0.1) }
    sessions = []
    super.tearDown()
  }

  /// A raw PTY whose child runs `script` under /bin/sh; its output is collected on a background thread.
  private func start(_ script: String) throws -> (PTYSession, Output) {
    let session = PTYSession(configuration: .init(harnessPath: "/bin/sh", arguments: ["-c", script]))
    try session.start()
    sessions.append(session)
    let output = Output()
    Thread.detachNewThread { _ = try? session.readAll(sink: { output.append($0.bytes) }) }
    return (session, output)
  }

  private final class Output: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes = Data()

    func append(_ data: Data) { lock.withLock { bytes.append(data) } }
    var text: String { lock.withLock { String(decoding: bytes, as: UTF8.self) } }
  }

  private func waitUntil(timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if condition() { return true }
      usleep(5_000)
    }
    return condition()
  }

  /// ⟲ (B1) A child that never reads its input: a large bounded write gives up at its deadline with
  /// how much went in, instead of blocking forever.
  func testABoundedWriteToAChildThatDoesNotReadTimesOut() throws {
    let (session, _) = try start("sleep 20")
    let result = WriteResult()
    let done = expectation(description: "the write returned")
    Thread.detachNewThread {
      do {
        try session.write(Data(repeating: 0x61, count: 64 * 1024), within: 0.3)
        result.set(nil)
      } catch {
        result.set(error)
      }
      done.fulfill()
    }
    wait(for: [done], timeout: 5)
    guard case PTYSessionError.writeTimedOut(let written)? = result.value else {
      return XCTFail("the write did not give up at its deadline: \(String(describing: result.value))")
    }
    XCTAssertLessThan(written, 64 * 1024)
  }

  /// A child that reads: a bounded write goes in whole.
  func testABoundedWriteToAReadingChildGoesInWhole() throws {
    let (session, output) = try start("stty raw -echo; head -c 5000; printf DONE")
    usleep(300_000)
    try session.write(Data(repeating: 0x61, count: 5_000), within: 5)
    XCTAssertTrue(waitUntil(timeout: 10) { output.text.contains("DONE") }, output.text.suffix(80).description)
  }

  /// ⟲ (B12) Another writer's bytes (keys, the read loop's color replies) never land inside a bounded
  /// write: they come before it or after it, whole.
  func testWritesNeverInterleave() throws {
    let (session, output) = try start("stty raw -echo; cat")
    usleep(300_000)
    let paste = Data(repeating: 0x61, count: 4_000)
    let pasted = expectation(description: "pasted")
    DispatchQueue.global().async {
      try? session.write(paste, within: 10)
      pasted.fulfill()
    }
    for _ in 0..<200 {
      try session.write(Data("b".utf8))
      usleep(200)
    }
    wait(for: [pasted], timeout: 15)
    XCTAssertTrue(waitUntil(timeout: 10) { output.text.filter { $0 == "a" }.count == 4_000 && output.text.filter { $0 == "b" }.count == 200 })
    let text = output.text
    let firstA = try XCTUnwrap(text.firstIndex(of: "a"))
    let lastA = try XCTUnwrap(text.lastIndex(of: "a"))
    XCTAssertFalse(text[firstA...lastA].contains("b"), "a key landed inside the paste")
  }
}

/// What a write on another thread ended with.
private final class WriteResult: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: Error??

  func set(_ value: Error?) { lock.withLock { stored = .some(value) } }
  /// The error it threw; nil while it runs or when it went in whole.
  var value: Error? { lock.withLock { stored ?? nil } }
}

/// review-i1b round 2, N1: the master is non-blocking and every write goes out as whole spans, so a
/// bracketed paste reaches the reader the way a terminal sends one: its start marker and first chunk in
/// one read, never `ESC` alone. The reader is a Perl `sysread` counter (no CLI).
final class WholeSpanWriteTests: XCTestCase {
  private var sessions: [PTYSession] = []
  private var folder: URL!

  override func setUpWithError() throws {
    folder = URL(fileURLWithPath: "/private/tmp").appendingPathComponent("commandos-i1b-write-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  override func tearDown() {
    for session in sessions { _ = try? session.terminate(gracePeriod: 0.1) }
    sessions = []
    try? FileManager.default.removeItem(at: folder)
    super.tearDown()
  }

  /// Reads stdin raw until `total` bytes came, logging each read's length and first bytes (hex).
  private static let counter = #"""
    use strict; use warnings; use Time::HiRes qw(sleep);
    my ($total, $log, $pause, $size) = @ARGV;
    system("stty raw -echo");
    open(my $out, '>', $log) or die "log: $!";
    my $got = 0;
    while ($got < $total) {
      my $n = sysread(STDIN, my $chunk, $size);
      last unless $n;
      $got += $n;
      printf $out "%d %s\n", $n, unpack("H*", substr($chunk, 0, 8));
      sleep($pause) if $pause > 0;
    }
    close $out;
    print "DONE";
    sleep 1;
    """#

  private func startCounter(expecting total: Int, pause: Double = 0, readSize: Int = 65536) throws -> (PTYSession, URL, Output) {
    let script = folder.appendingPathComponent("counter.pl")
    try Data(Self.counter.utf8).write(to: script)
    let log = folder.appendingPathComponent("reads-\(UUID().uuidString).log")
    let session = PTYSession(
      configuration: .init(
        harnessPath: "/usr/bin/perl", arguments: [script.path, "\(total)", log.path, "\(pause)", "\(readSize)"]))
    try session.start()
    sessions.append(session)
    let output = Output()
    Thread.detachNewThread { _ = try? session.readAll(sink: { output.append($0.bytes) }) }
    usleep(400_000)  // stty raw is in place
    return (session, log, output)
  }

  final class Output: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes = Data()

    func append(_ data: Data) { lock.withLock { bytes.append(data) } }
    var text: String { lock.withLock { String(decoding: bytes, as: UTF8.self) } }
  }

  private func reads(_ log: URL, output: Output, timeout: TimeInterval = 15) throws -> [(length: Int, head: String)] {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline, !output.text.contains("DONE") { usleep(10_000) }
    XCTAssertTrue(output.text.contains("DONE"), "the reader never got every byte")
    return try String(contentsOf: log, encoding: .utf8).split(separator: "\n").map { line in
      let parts = line.split(separator: " ")
      return (Int(parts[0]) ?? 0, parts.count > 1 ? String(parts[1]) : "")
    }
  }

  private static let pasteStart = Data("\u{1B}[200~".utf8)
  private static let pasteEnd = Data("\u{1B}[201~".utf8)

  private func paste(_ count: Int) -> Data {
    Self.pasteStart + Data(repeating: 0x61, count: count - 12) + Self.pasteEnd
  }

  /// Busy threads for the duration of `body` (the same rules under load).
  private func underLoad(_ body: () throws -> Void) rethrows {
    let stop = Output()
    for _ in 0..<4 {
      Thread.detachNewThread {
        var spin = 0
        while !stop.text.contains("stop") { spin &+= 1 }
      }
    }
    defer { stop.append(Data("stop".utf8)) }
    try body()
  }

  /// ⟲ A 300-byte preface paste reaches the reader in one read that starts with the whole start marker
  /// — idle and under load.
  func testAPrefacePasteArrivesInOneRead() throws {
    for loaded in [false, true] {
      let run = {
        let (session, log, output) = try self.startCounter(expecting: 300)
        try session.write(self.paste(300), within: 2)
        let reads = try self.reads(log, output: output)
        XCTAssertEqual(reads.map(\.length), [300], "loaded \(loaded)")
        XCTAssertTrue(reads.first?.head.hasPrefix("1b5b3230307e") == true, "loaded \(loaded): \(reads.first?.head ?? "")")
      }
      if loaded { try underLoad(run) } else { try run() }
    }
  }

  /// ⟲ A 32 KB paste into a reader that falls behind: whole spans, not a trickle — the first read
  /// starts with the whole marker, and no read is a lone ESC.
  func testALargePasteIntoASlowReaderGoesInWholeSpans() throws {
    let (session, log, output) = try startCounter(expecting: 32 * 1024, pause: 0.002, readSize: 1024)
    try session.write(paste(32 * 1024), within: 20)
    let reads = try reads(log, output: output, timeout: 30)
    XCTAssertTrue(reads.first?.head.hasPrefix("1b5b3230307e") == true, reads.first?.head ?? "")
    XCTAssertFalse(reads.contains { $0.length == 1 && $0.head == "1b" }, "ESC arrived alone")
    XCTAssertLessThan(reads.count, 32 * 1024 / 64, "the paste trickled in: \(reads.count) reads")
  }

  /// ⟲ The read loop on the non-blocking master: output that comes in bursts with pauses still flows,
  /// and the child's exit is still the end of the stream — idle and under load.
  func testTheReadLoopWaitsForOutputAndSeesTheExit() throws {
    for loaded in [false, true] {
      let run = {
        let session = PTYSession(
          configuration: .init(harnessPath: "/bin/sh", arguments: ["-c", "printf a; sleep 0.3; printf b; sleep 0.3; printf c"]))
        try session.start()
        self.sessions.append(session)
        let output = Output()
        let ended = self.expectation(description: "the stream ended")
        Thread.detachNewThread {
          _ = try? session.readAll(sink: { output.append($0.bytes) })
          ended.fulfill()
        }
        self.wait(for: [ended], timeout: 10)
        XCTAssertEqual(output.text, "abc", "loaded \(loaded)")
      }
      if loaded { try underLoad(run) } else { try run() }
    }
  }

  /// ⟲ (nit) A deadline weeks away is the longest `poll` wait, never a trap; a past one is zero; none
  /// waits forever.
  func testThePollTimeoutSaturates() {
    let now = Date()
    XCTAssertEqual(PTYSession.pollTimeoutMilliseconds(until: now.addingTimeInterval(30 * 24 * 3_600), now: now), Int32.max)
    XCTAssertEqual(PTYSession.pollTimeoutMilliseconds(until: now.addingTimeInterval(0.25), now: now), 250)
    XCTAssertEqual(PTYSession.pollTimeoutMilliseconds(until: now.addingTimeInterval(-1), now: now), 0)
    XCTAssertEqual(PTYSession.pollTimeoutMilliseconds(until: nil, now: now), -1)
  }
}
