import Foundation
import TerminalCore
import XCTest

@testable import TerminalTheming

/// core-three A6a: a staged successor's headless terminal answers only the cursor-position report, at
/// the size of the cell the pane will take; a Claude pane gets no answer at all.
final class StagedPaneTerminalTests: XCTestCase {
  private static let escape = "\u{1B}"

  /// ⟲ Device attributes, status, colors and the private cursor report go unanswered; the plain
  /// cursor-position report is answered once, with where the cursor is.
  func testOnlyACursorPositionReportIsAnswered() {
    let replies = Replies()
    let terminal = StagedPaneTerminal(rows: 24, columns: 80, answersCursorPosition: true, reply: replies.add)
    let queries = ["[c", "[>c", "[5n", "]11;?\u{07}", "[?6n"].map { Self.escape + $0 }.joined()

    terminal.feed(frame(queries + "abc" + Self.escape + "[6n"))

    XCTAssertEqual(replies.all, [Self.escape + "[1;4R"])
    XCTAssertEqual(terminal.answeredCount, 1)
  }

  /// ⟲ The answer comes from the cell's size: 25 characters wrap once in a 20-column cell.
  func testTheReportFollowsTheCellsSize() {
    let replies = Replies()
    let terminal = StagedPaneTerminal(rows: 10, columns: 20, answersCursorPosition: true, reply: replies.add)

    terminal.feed(frame(String(repeating: "x", count: 25) + Self.escape + "[6n"))

    XCTAssertEqual(replies.all, [Self.escape + "[2;6R"])
  }

  /// ⟲ A Claude pane's staged terminal answers nothing (C0 ran Claude with no answers).
  func testAPaneThatTakesNoAnswersGetsNone() {
    let replies = Replies()
    let terminal = StagedPaneTerminal(rows: 24, columns: 80, answersCursorPosition: false, reply: replies.add)

    terminal.feed(frame(Self.escape + "[6n" + Self.escape + "[c"))

    XCTAssertEqual(replies.all, [])
  }

  func testOnlyTheExactReportShapeCounts() {
    let report = { (text: String) in StagedPaneTerminal.cursorPosition(ArraySlice(Array(text.utf8))) != nil }
    XCTAssertEqual(StagedPaneTerminal.cursorPosition(ArraySlice(Array((Self.escape + "[12;3R").utf8)))?.row, 12)
    XCTAssertEqual(StagedPaneTerminal.cursorPosition(ArraySlice(Array((Self.escape + "[12;3R").utf8)))?.column, 3)
    XCTAssertNotNil(StagedPaneTerminal.cursorPosition([0x9B, 0x31, 0x3B, 0x31, 0x52]))
    XCTAssertFalse(report(Self.escape + "[99999;3R"), "a number no terminal has")
    XCTAssertFalse(report(Self.escape + "[?12;3;1R"))
    XCTAssertFalse(report(Self.escape + "[12R"))
    XCTAssertFalse(report(Self.escape + "[;3R"))
    XCTAssertFalse(report(Self.escape + "[0n"))
    XCTAssertFalse(report(Self.escape + "[?1;2c"))
  }

  /// ⟲ A fake CLI on a real PTY that waits for the cursor report before it draws (as codex-cli does)
  /// starts when the staged terminal is the pane's only reader, and hears exactly one answer.
  func testAFakeCLIThatBlocksOnTheCursorReportStarts() throws {
    let script = #"""
      use POSIX; $| = 1;
      my $t = POSIX::Termios->new; $t->getattr(0);
      $t->setlflag($t->getlflag & ~(ICANON | ECHO)); $t->setattr(0, TCSANOW);
      print "boot\r\n\e[6n";
      my $reply = ''; local $SIG{ALRM} = sub { print "no answer\r\n"; exit 1 }; alarm 5;
      while ($reply !~ /R/) { sysread(STDIN, my $c, 1) or last; $reply .= $c }
      alarm 0; $reply =~ s/\e/ESC/g;
      print "started $reply\r\n";
      my $more = ''; local $SIG{ALRM} = sub { print "extra [$more]\r\n"; exit 0 }; alarm 1;
      while (1) { sysread(STDIN, my $c, 1) or last; $more .= $c }
      """#
    let session = PTYSession(
      configuration: .init(
        harnessPath: "/usr/bin/perl", arguments: ["-e", script], environment: ["PATH": "/usr/bin:/bin"],
        lineDiscipline: .defaultCooked, initialRows: 30, initialColumns: 100))
    let output = Output()
    let terminal = StagedPaneTerminal(rows: 30, columns: 100, answersCursorPosition: true) { row, column in
      try? session.write(Data("\u{1B}[\(row);\(column)R".utf8))
    }
    try session.start()
    let readerDone = DispatchSemaphore(value: 0)
    Thread.detachNewThread {
      _ = try? session.readAll { frame in
        terminal.feed(frame)
        output.append(frame.bytes)
      }
      readerDone.signal()
    }
    defer {
      session.killUnreapedChild()
      XCTAssertEqual(readerDone.wait(timeout: .now() + 10), .success, "the reader never finished")
    }

    XCTAssertTrue(output.wait(for: "extra [", timeout: 10), "the CLI never finished: \(output.all)")
    XCTAssertTrue(output.all.contains("started ESC[2;1R"), output.all)
    XCTAssertTrue(output.all.contains("extra []"), "a second answer reached the CLI: \(output.all)")
  }

  // MARK: - Helpers

  /// ⟲ I28 (corc4's ruling): stopping returns the last frame it read, and from then on it reads and
  /// answers nothing — so a frame after the bound is the adopting view's to answer, never both.
  func testStopReturnsTheLastFrameReadAndThenReadsNothing() {
    let replies = Replies()
    let terminal = StagedPaneTerminal(rows: 24, columns: 80, answersCursorPosition: true, reply: replies.add)
    terminal.feed(frame("boot\r\n", sequence: 1))
    terminal.feed(frame(Self.escape + "[6n", sequence: 2))

    let bound = terminal.stop()
    terminal.feed(frame(Self.escape + "[6n", sequence: 3))

    XCTAssertEqual(bound, 2)
    XCTAssertEqual(replies.all, [Self.escape + "[2;1R"], "a frame after the stop was answered")
    XCTAssertEqual(terminal.stop(), 2, "a frame after the stop moved the bound")
  }

  /// ⟲ The stop and the bound are one step, also while the read loop feeds it: the frames it answered
  /// are exactly frames 1 through the bound, so no frame is read after the bound was taken.
  func testNoFrameIsReadBetweenTheBoundAndTheStop() {
    for round in 0..<200 {
      let replies = Replies()
      let terminal = StagedPaneTerminal(rows: 24, columns: 80, answersCursorPosition: true, reply: replies.add)
      let feeding = DispatchSemaphore(value: 0)
      let fed = DispatchSemaphore(value: 0)
      Thread.detachNewThread {
        for sequence in UInt64(1)...400 {
          if sequence == 20 { feeding.signal() }
          terminal.feed(self.frame(Self.escape + "[6n", sequence: sequence))
        }
        fed.signal()
      }
      feeding.wait()

      let bound = terminal.stop()

      XCTAssertEqual(fed.wait(timeout: .now() + 10), .success, "the feeder never finished")
      XCTAssertEqual(UInt64(replies.all.count), bound ?? 0, "round \(round): a frame after the bound was answered")
      if UInt64(replies.all.count) != bound ?? 0 { return }
    }
  }

  /// A terminal that read nothing has no bound: the view answers every frame.
  func testATerminalThatReadNothingHasNoBound() {
    let terminal = StagedPaneTerminal(rows: 24, columns: 80, answersCursorPosition: true) { _, _ in }
    XCTAssertNil(terminal.stop())
  }

  private func frame(_ text: String, sequence: UInt64 = 0) -> TerminalFrame {
    TerminalFrame(sessionID: UUID(), sequence: sequence, monotonicNanoseconds: 0, bytes: Data(text.utf8))
  }
}

private final class Replies: @unchecked Sendable {
  private let lock = NSLock()
  private var replies: [String] = []

  /// Records each answer as the report the pane writes for it.
  func add(_ row: UInt16, _ column: UInt16) { lock.withLock { replies.append("\u{1B}[\(row);\(column)R") } }
  var all: [String] { lock.withLock { replies } }
}

private final class Output: @unchecked Sendable {
  private let condition = NSCondition()
  private var text = ""

  func append(_ bytes: Data) {
    condition.lock()
    text += String(decoding: bytes, as: UTF8.self)
    condition.broadcast()
    condition.unlock()
  }

  func wait(for marker: String, timeout: TimeInterval) -> Bool {
    let deadline = Date(timeIntervalSinceNow: timeout)
    condition.lock()
    defer { condition.unlock() }
    while !text.contains(marker) {
      if !condition.wait(until: deadline) { return text.contains(marker) }
    }
    return true
  }

  var all: String {
    condition.lock()
    defer { condition.unlock() }
    return text
  }
}
