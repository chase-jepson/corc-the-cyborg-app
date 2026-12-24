import AppKit
import CommandOSShell
import SessionPaneCore
import SwiftTerm
import TerminalCore
import TerminalTheming
import XCTest

/// The joint I28 test (core-three I1b #6 with I1c #2): exactly one cursor-report answer reaches a
/// successor's PTY for each query, across stage and adopt — with the real pieces. A fake CLI on a real
/// PTY pane asks `CSI 6 n` and waits for the answer: at start, while only I1c's `StagedPaneTerminal`
/// reads the pane; after adopt stopped that terminal (`stop()`, its bound) but before the view attached;
/// and live, once a real SwiftTerm `TerminalView` reads the pane. The view is fed and answers exactly as
/// the App's `PaneTerminalCoordinator` does it: `FirstAttachReplay` tags the replayed frames at or below
/// the bound, and I1b's `PaneInputRouter` drops the view's answers to them.
@MainActor
final class AdoptedSuccessorQueryTests: XCTestCase {
  private static let escape = "\u{1B}"

  /// ⟲ Each query is answered once: the staged terminal answers the first; the view drops its own
  /// answer to that replayed frame, answers the second (it landed after the stop, before the attach:
  /// nobody else ever will) and the third (live). Nothing more reaches the CLI.
  func testEveryCursorQueryIsAnsweredOnceAcrossStageAndAdopt() async throws {
    let scratch = URL(fileURLWithPath: "/private/tmp").appendingPathComponent("commandos-i1c-joint-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: scratch) }
    let registry = SessionRegistry(launcher: SessionLauncher(launchEnvironment: ProcessLaunchEnvironment(base: [:])))
    let id = try registry.create(
      request: SessionLaunchRequest(
        commandName: "perl", configuredExecutablePath: "/usr/bin/perl", arguments: ["-e", Self.cli, scratch.path],
        projectDirectory: scratch.path),
      baseEnvironment: ["PATH": "/usr/bin:/bin"], size: PaneSize(rows: 24, columns: 80))
    let pane = try XCTUnwrap(registry.pane(id))
    defer { registry.close(id) }

    // Stage, as the launcher does: the headless terminal is the pane's reader; the pane is never hidden.
    let staged = StagedPaneTerminal(rows: 24, columns: 80, answersCursorPosition: true) { [weak pane] row, column in
      try? pane?.answerCursorPosition(row: row, column: column, within: 1)
    }
    pane.focus(sink: staged.feed)
    let first = try await contents(scratch, "first")
    // Adopt: the staged terminal stops and its bound is read; the next query lands before any view.
    let bound = try XCTUnwrap(staged.stop(), "the staged terminal read nothing")
    mark(scratch, "stopped")
    _ = try await contents(scratch, "asked-second")
    try await Task.sleep(for: .milliseconds(200))
    // The view's first attach, with the bound the seam handed over.
    let view = TerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
    view.getTerminal().resize(cols: 80, rows: 24)
    let coordinator = ViewCoordinator(pane: pane)
    view.terminalDelegate = coordinator
    coordinator.attach(to: view, answeredThrough: bound)
    let second = try await contents(scratch, "second")
    mark(scratch, "attached")
    let third = try await contents(scratch, "third")
    let extra = try await contents(scratch, "extra")

    XCTAssertEqual(first, Self.escape + "[2;1R")
    XCTAssertTrue(second.hasSuffix("R"), "the query after the stop was never answered: \(second.debugDescription)")
    XCTAssertTrue(third.hasSuffix("R"), "the live query was never answered: \(third.debugDescription)")
    XCTAssertEqual(extra, "0", "a query was answered twice")
    XCTAssertEqual(staged.answeredCount, 1)
    XCTAssertEqual(coordinator.droppedReplayAnswers, 1, "the view's answer to the staged terminal's frame got through")
    XCTAssertEqual(coordinator.forwardedReports, 2)
  }

  /// ⟲ #89: the view comes at adopt, with no window and no frame, at the PTY's size, not at a first mount. Each query is still answered once, every frame of the pane reaches the view exactly once and in
  /// order, and the view's rows are what a terminal of that size makes of the same bytes. A first mount later embeds this view and replays nothing. Mutants: `FirstAttachReplay` marks no replay; the replay starts a frame late.
  func testAViewMadeAtAdoptWithNoWindowReadsEachFrameOnceAndAnswersEachQueryOnce() async throws {
    let scratch = URL(fileURLWithPath: "/private/tmp").appendingPathComponent("commandos-unseen-joint-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: scratch) }
    let registry = SessionRegistry(launcher: SessionLauncher(launchEnvironment: ProcessLaunchEnvironment(base: [:])))
    let id = try registry.create(
      request: SessionLaunchRequest(
        commandName: "perl", configuredExecutablePath: "/usr/bin/perl", arguments: ["-e", Self.cli, scratch.path],
        projectDirectory: scratch.path),
      baseEnvironment: ["PATH": "/usr/bin:/bin"], size: PaneSize(rows: 19, columns: 58))
    let pane = try XCTUnwrap(registry.pane(id))
    defer { registry.close(id) }

    let staged = StagedPaneTerminal(rows: 19, columns: 58, answersCursorPosition: true) { [weak pane] row, column in
      try? pane?.answerCursorPosition(row: row, column: column, within: 1)
    }
    pane.focus(sink: staged.feed)
    _ = try await contents(scratch, "first")
    let bound = try XCTUnwrap(staged.stop(), "the staged terminal read nothing")
    mark(scratch, "stopped")
    _ = try await contents(scratch, "asked-second")
    try await Task.sleep(for: .milliseconds(200))

    // Adopt: the size the PTY has, no frame, no window, no mount.
    let size = try XCTUnwrap(pane.session.windowSize())
    let view = FirstShowView.preferences.makeTerminalView(cells: (Int(size.columns), Int(size.rows)))
    let coordinator = ViewCoordinator(pane: pane)
    view.terminalDelegate = coordinator
    coordinator.attach(to: view, answeredThrough: bound)
    let second = try await contents(scratch, "second")
    mark(scratch, "attached")
    let third = try await contents(scratch, "third")
    let extra = try await contents(scratch, "extra")

    XCTAssertTrue(second.hasSuffix("R"), "the query after the stop was never answered: \(second.debugDescription)")
    XCTAssertTrue(third.hasSuffix("R"), "the live query was never answered: \(third.debugDescription)")
    XCTAssertEqual(extra, "0", "a query was answered twice")
    XCTAssertEqual(staged.answeredCount, 1)
    XCTAssertEqual(coordinator.droppedReplayAnswers, 1, "the view's answer to the staged terminal's frame got through")
    XCTAssertEqual(coordinator.forwardedReports, 2)
    XCTAssertNil(view.window)
    XCTAssertEqual(view.frame.size, .zero)
    XCTAssertEqual(coordinator.sizeChanges, 0, "making the view told the PTY nothing")

    // Every frame once, in order, none lost; and what it holds is what the bytes say at that size.
    try await Task.sleep(for: .milliseconds(100))
    let frames = pane.scrollback.snapshot
    XCTAssertFalse(frames.isEmpty)
    XCTAssertEqual(coordinator.fedSequences, frames.map(\.sequence), "a frame lost, or read twice")
    let control = FirstShowView.preferences.makeTerminalView(cells: (58, 19))
    for frame in frames { control.feed(byteArray: ArraySlice(frame.bytes)) }
    XCTAssertEqual(TerminalScreenRows.rows(of: view.getTerminal()), TerminalScreenRows.rows(of: control.getTerminal()))
    XCTAssertEqual(view.getTerminal().cols, 58)
    XCTAssertEqual(view.getTerminal().rows, 19)
  }

  /// A fake CLI that asks for the cursor three times and waits for each answer (5 s), then counts every
  /// byte it gets for 1 s. `$ARGV[0]` is its scratch folder; each answer goes to a file.
  private static let cli = #"""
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

  private func mark(_ folder: URL, _ name: String) {
    FileManager.default.createFile(atPath: folder.appendingPathComponent(name).path, contents: nil)
  }

  /// Polls up to 10 s for `name`, letting the main actor feed the view meanwhile.
  private func contents(_ folder: URL, _ name: String) async throws -> String {
    let file = folder.appendingPathComponent(name)
    for _ in 0..<500 where !FileManager.default.fileExists(atPath: file.path) {
      try await Task.sleep(for: .milliseconds(20))
    }
    try await Task.sleep(for: .milliseconds(20))
    return try String(contentsOf: file, encoding: .utf8)
  }
}

/// The App's `PaneTerminalCoordinator` (TerminalViewStore.swift), reduced to its I28 path: frames tagged
/// at sink-call time by `FirstAttachReplay`, fed to the view on the main thread between the router's
/// `willFeed`/`didFeed`, and every write SwiftTerm makes routed before it reaches the PTY.
private final class ViewCoordinator: NSObject, TerminalViewDelegate, @unchecked Sendable {
  private let pane: SessionPane
  private weak var terminalView: TerminalView?
  private var input = PaneInputRouter()
  private(set) var droppedReplayAnswers = 0
  private(set) var forwardedReports = 0
  private(set) var sizeChanges = 0
  /// Every frame the view took, in order.
  private(set) var fedSequences: [UInt64] = []

  init(pane: SessionPane) {
    self.pane = pane
  }

  func attach(to view: TerminalView, answeredThrough: UInt64?) {
    terminalView = view
    let replay = answeredThrough.map(FirstAttachReplay.init(answeredThrough:))
    let focus = { [weak self, pane] in
      pane.focus { frame in
        let bytes = ArraySlice(frame.bytes)
        let isAnswered = replay?.isAnswered(frame.sequence) ?? false
        let sequence = frame.sequence
        DispatchQueue.main.async {
          self?.fedSequences.append(sequence)
          self?.feed(bytes, isAnswered: isAnswered)
        }
      }
    }
    if let replay { replay.attaching(focus) } else { focus() }
  }

  @MainActor
  private func feed(_ bytes: ArraySlice<UInt8>, isAnswered: Bool) {
    guard let terminalView else { return }
    input.willFeed(isAnswered: isAnswered)
    terminalView.feed(byteArray: bytes)
    input.didFeed()
  }

  func send(source: TerminalView, data: ArraySlice<UInt8>) {
    let bytes = Data(data)
    switch input.route(bytes) {
    case .dropReplayAnswer:
      droppedReplayAnswers += 1
    case .forward:
      if String(decoding: bytes, as: UTF8.self).hasSuffix("R") { forwardedReports += 1 }
      try? pane.write(bytes)
    case .dropLocked:
      break
    }
  }

  func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) { sizeChanges += 1 }
  func setTerminalTitle(source: TerminalView, title: String) {}
  func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
  func scrolled(source: TerminalView, position: Double) {}
  func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
  func clipboardCopy(source: TerminalView, content: Data) {}
  func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}
