import AppKit
import CommandOSShell
import SessionPaneCore
import SwiftTerm
import TerminalCore
import TerminalTheming
import XCTest

/// core-three A6a and the I28 handover, against SwiftTerm itself. A staged successor's headless terminal
/// answers its cursor report as the pane's real view would, and when a view takes the pane over — its
/// first attach replays the pane's whole output and takes the headless terminal's place as the pane's
/// reader — dropping the view's answers to that replay leaves each query answered exactly once. The
/// joint test with the real `PaneTerminalCoordinator` (I1b) lands after both lanes merge; here a
/// stand-in view keeps that rule.
final class StagedSuccessorReplayTests: XCTestCase {
  private static let escape = "\u{1B}"

  /// ⟲ The headless terminal's cursor report is the real view's at the same size: wrapped text, a
  /// cursor move and a scroll, then `CSI 6 n`.
  @MainActor
  func testTheStagedAnswerIsTheRealViewsAtTheCellsSize() throws {
    let output = Array(
      (String(repeating: "x", count: 47) + "\r\n" + Self.escape + "[3C" + "ab\r\n\r\n\r\n\r\n\r\n\r\n\r\n\r\n\r\nz" + Self.escape + "[6n").utf8)
    let viewAnswers = ViewCapture()
    let view = TerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
    view.terminalDelegate = viewAnswers
    view.getTerminal().resize(cols: 20, rows: 8)
    let stagedAnswers = Answers()
    let staged = StagedPaneTerminal(rows: 8, columns: 20, answersCursorPosition: true, reply: stagedAnswers.add)

    view.feed(byteArray: output[...])
    staged.feed(TerminalFrame(sessionID: UUID(), sequence: 0, monotonicNanoseconds: 0, bytes: Data(output)))

    let viewReport = String(decoding: viewAnswers.sent, as: UTF8.self)
    XCTAssertTrue(viewReport.hasSuffix("R"), "the real view gave no cursor report: \(viewReport.debugDescription)")
    XCTAssertEqual(stagedAnswers.all, [viewReport])
  }

  /// ⟲ I28 on a real pane, by corc4's rule: the view drops its answer to a frame only when the staged
  /// terminal read that frame (its sequence is at most the bound `stop()` returned). A fake CLI asks for
  /// the cursor three times: at start, while only the staged terminal reads the pane (it answers); after
  /// adopt stopped that terminal but before the view attached (nobody reads it yet: the view's replay
  /// must answer it, or Codex would wait forever); and live, after the view attached. The CLI hears
  /// exactly one answer per query.
  func testEachQueryIsAnsweredOnceAcrossStageAndAdopt() throws {
    let scratch = URL(fileURLWithPath: "/private/tmp").appendingPathComponent("commandos-i1c-replay-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: scratch) }
    let script = #"""
      use POSIX; $| = 1;
      my $t = POSIX::Termios->new; $t->getattr(0); $t->setlflag($t->getlflag & ~(ICANON | ECHO)); $t->setattr(0, TCSANOW);
      sub mark { open(my $f, ">", "$ARGV[0]/$_[0]"); close $f }
      sub wait_for { for (1..500) { last if -e "$ARGV[0]/$_[0]"; select(undef, undef, undef, 0.01) } }
      sub ask { my ($name) = @_; print "\e[6n"; mark("asked-$name"); my $r = ''; local $SIG{ALRM} = sub { $r = 'none' };
        alarm 5; while ($r !~ /R|none/) { sysread(STDIN, my $c, 1) or last; $r .= $c } alarm 0;
        open(my $f, ">", "$ARGV[0]/$name"); print $f $r; close $f }
      print "boot\r\n"; ask("first");
      wait_for("stopped"); ask("second");
      wait_for("attached"); ask("third");
      my $extra = ''; local $SIG{ALRM} = sub { open(my $f, ">", "$ARGV[0]/extra"); print $f length($extra); close $f; exit 0 };
      alarm 1; while (1) { sysread(STDIN, my $c, 1) or last; $extra .= $c }
      """#
    let registry = SessionRegistry(launcher: SessionLauncher(launchEnvironment: ProcessLaunchEnvironment(base: [:])))
    let id = try registry.create(
      request: SessionLaunchRequest(
        commandName: "perl", configuredExecutablePath: "/usr/bin/perl", arguments: ["-e", script, scratch.path],
        projectDirectory: scratch.path),
      baseEnvironment: ["PATH": "/usr/bin:/bin"])
    let pane = try XCTUnwrap(registry.pane(id))
    defer { registry.close(id) }
    // As the launcher stages it: the headless terminal is the pane's reader, and the pane is never hidden.
    let staged = StagedPaneTerminal(rows: 24, columns: 80, answersCursorPosition: true) { [weak pane] row, column in
      try? pane?.answerCursorPosition(row: row, column: column, within: 1)
    }
    pane.focus(sink: staged.feed)
    let first = try contents(scratch, "first")

    // Adopt: the staged terminal stops and its bound is read; the next query lands before the view.
    let bound = try XCTUnwrap(staged.stop(), "the staged terminal read nothing")
    mark(scratch, "stopped")
    _ = try contents(scratch, "asked-second")
    usleep(200_000)
    let view = ReplayingView(rows: 24, columns: 80, droppingThrough: bound) { [weak pane] reply in
      try? pane?.session.write(reply)
    }
    view.attach(to: pane)
    let second = try contents(scratch, "second")
    mark(scratch, "attached")
    let third = try contents(scratch, "third")
    let extra = try contents(scratch, "extra")

    XCTAssertEqual(first, Self.escape + "[2;1R")
    XCTAssertTrue(second.hasSuffix("R"), "the query after the stop was never answered: \(second.debugDescription)")
    XCTAssertTrue(third.hasSuffix("R"), "the live query was never answered: \(third.debugDescription)")
    XCTAssertEqual(extra, "0", "a query was answered twice")
    XCTAssertEqual(staged.answeredCount, 1)
    XCTAssertEqual(view.counts, ReplayingView.Counts(dropped: 1, answered: 2))
  }

  private func mark(_ folder: URL, _ name: String) {
    FileManager.default.createFile(atPath: folder.appendingPathComponent(name).path, contents: nil)
  }

  /// Polls up to 10 s for `name` in `folder`.
  private func contents(_ folder: URL, _ name: String) throws -> String {
    let file = folder.appendingPathComponent(name)
    for _ in 0..<500 where !FileManager.default.fileExists(atPath: file.path) { usleep(20_000) }
    usleep(20_000)
    return try String(contentsOf: file, encoding: .utf8)
  }
}

/// A view stand-in that keeps corc4's I28 rule: it drops its answers to the frames up to `bound` — the
/// staged terminal read those — and answers every later frame, replayed or live. Its engine is
/// SwiftTerm's, as a `TerminalView`'s is.
private final class ReplayingView: TerminalDelegate, @unchecked Sendable {
  struct Counts: Equatable {
    var dropped = 0
    var answered = 0
  }

  private let lock = NSLock()
  private var terminal: Terminal!
  private let bound: UInt64
  private let write: @Sendable (Data) -> Void
  private var isFeedingReadFrame = false
  private var tally = Counts()

  init(rows: Int, columns: Int, droppingThrough bound: UInt64, write: @escaping @Sendable (Data) -> Void) {
    self.bound = bound
    self.write = write
    terminal = Terminal(delegate: self, options: TerminalOptions(cols: columns, rows: rows))
  }

  func attach(to pane: SessionPane) {
    pane.focus { [self] frame in feed(frame) }
  }

  private func feed(_ frame: TerminalFrame) {
    lock.withLock {
      isFeedingReadFrame = frame.sequence <= bound
      terminal.feed(byteArray: [UInt8](frame.bytes))
      isFeedingReadFrame = false
    }
  }

  func send(source: Terminal, data: ArraySlice<UInt8>) {
    if isFeedingReadFrame {
      tally.dropped += 1
    } else {
      tally.answered += 1
      write(Data(data))
    }
  }

  var counts: Counts { lock.withLock { tally } }
}

private final class ViewCapture: NSObject, TerminalViewDelegate {
  var sent = Data()
  func send(source: TerminalView, data: ArraySlice<UInt8>) { sent.append(contentsOf: data) }
  func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
  func setTerminalTitle(source: TerminalView, title: String) {}
  func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
  func scrolled(source: TerminalView, position: Double) {}
  func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
  func clipboardCopy(source: TerminalView, content: Data) {}
  func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}

private final class Answers: @unchecked Sendable {
  private let lock = NSLock()
  private var answers: [String] = []

  /// Records each answer as the report the pane writes for it.
  func add(_ row: UInt16, _ column: UInt16) { lock.withLock { answers.append("\u{1B}[\(row);\(column)R") } }
  var all: [String] { lock.withLock { answers } }
}
