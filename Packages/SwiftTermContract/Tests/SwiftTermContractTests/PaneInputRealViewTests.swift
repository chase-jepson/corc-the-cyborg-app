import AppKit
@testable import SessionPaneCore
import SwiftTerm
import XCTest

/// The keystroke tap and the replay rule (core-three I1b #2, #6) against a real SwiftTerm 1.18.0
/// `TerminalView`: every write the view sends goes through `PaneInputRouter`, exactly as
/// `PaneTerminalCoordinator.send` routes it, and the router's verdict is checked on what SwiftTerm
/// really sends — its answers to a program's queries, a Return, typed text, kitty key events.
@MainActor
final class PaneInputRealViewTests: XCTestCase {
  /// The coordinator's routing, kept here as a delegate: what would reach the PTY.
  private final class Routed: NSObject, TerminalViewDelegate {
    var router = PaneInputRouter()
    var forwarded: [(kind: PaneInputKind, bytes: Data)] = []
    var dropped: [Data] = []
    var write: ((Data) -> Void)?

    func send(source: TerminalView, data: ArraySlice<UInt8>) {
      let bytes = Data(data)
      if case .forward(let kind) = router.route(bytes) {
        forwarded.append((kind, bytes))
        write?(bytes)
      } else {
        dropped.append(bytes)
      }
    }

    /// Feeds one frame as the coordinator does: bracketed by the router, `isAnswered` for a replayed
    /// frame of an adopted successor (`FirstAttachReplay`).
    func feed(_ view: TerminalView, isAnswered: Bool = false, _ text: String) {
      router.willFeed(isAnswered: isAnswered)
      view.feed(byteArray: Array(text.utf8)[...])
      router.didFeed()
    }

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
    func clipboardCopy(source: TerminalView, content: Data) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
  }

  private func paneView(_ routed: Routed) -> TerminalView {
    let view = TerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
    view.optionAsMetaKey = TerminalOptionKey.isMetaByDefault
    view.terminalDelegate = routed
    return view
  }

  private final class ShellTurns: @unchecked Sendable {
    private let lock = NSLock()
    private var actions: [@MainActor @Sendable () -> Void] = []
    private var handed = 0
    private var clock: Double = 0

    func wake(_ action: @escaping @MainActor @Sendable () -> Void) { lock.withLock { actions.append(action) } }
    func now() -> Double { lock.withLock { clock += 1; return clock } }
    func published(_ count: Int) { lock.withLock { handed += count } }
    var publishedCount: Int { lock.withLock { handed } }
    @MainActor func oneTurn() throws {
      let next = try lock.withLock { try XCTUnwrap(actions.isEmpty ? nil : actions.removeFirst()) }
      next()
    }
  }

  /// A real child sends three separate cursor queries before the first frame is drawn. The first
  /// synchronous SwiftTerm reply tears down the old renderer. Its replacement owns only queries 2/3.
  func testShellReattachmentWithPendingQueriesRepliesExactlyOnceToTheRealChild() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let child = #"""
      use strict; use warnings; use IO::Select;
      system('/bin/stty','raw','-echo') == 0 or die 'stty'; $|=1;
      foreach my $n (1..3) {
        until (-e "step$n") { select(undef,undef,undef,.003) }
        print "\e[",$n,";4H\e[6n";
      }
      my $answers=''; my $in=IO::Select->new(\*STDIN);
      while ($in->can_read(length($answers)>=18 ? 0.15 : 3)) {
        my $count=sysread(STDIN,my $buffer,4096); last unless $count; $answers.=$buffer;
      }
      open(my $f,'>:raw','answers') or die $!; print $f $answers; close($f);
      """#
    let registry = SessionRegistry(launcher: SessionLauncher(launchEnvironment: .init(base: ["PATH": "/usr/bin:/bin"])))
    let id = try registry.create(request: SessionLaunchRequest(commandName: "perl", configuredExecutablePath: "/usr/bin/perl",
      arguments: ["-e", child], projectDirectory: directory.path))
    defer { _ = registry.close(id) }
    let pane = try XCTUnwrap(registry.pane(id))
    let turns = ShellTurns()
    let scheduler = ShellFrameScheduler(budget: 0.5, now: { turns.now() }, wake: { turns.wake($0) },
      wakeAfterContention: { turns.wake($0) })
    let routed = Routed()
    let view = paneView(routed)
    func drain() -> ShellFrameDrain {
      ShellFrameDrain(scheduler: scheduler, read: { pane.tryFrames(in: $0, limit: $1) }) { frame in
        routed.router.willFeed(isAnswered: false)
        view.feed(byteArray: ArraySlice(frame.bytes))
        routed.router.didFeed()
      }
    }
    func attach(_ d: ShellFrameDrain) throws -> SessionPane.ShellFrameAttachment {
      let deadline = Date().addingTimeInterval(3)
      repeat {
        if let attachment = pane.tryFocusOffsets(replay: { range in
          d.handed(range); turns.published(range.count)
        }, live: { offset, _ in
          d.handed(offset..<(offset + 1)); turns.published(1)
        }) { return attachment }
        usleep(2_000)
      } while Date() < deadline
      return try XCTUnwrap(nil as SessionPane.ShellFrameAttachment?, "could not acquire the test pane")
    }
    func waitFor(_ condition: () -> Bool) throws {
      let deadline = Date().addingTimeInterval(5)
      while !condition(), Date() < deadline { usleep(2_000) }
      _ = try XCTUnwrap(condition() ? true : nil, "the fixture did not reach its next checkpoint")
    }
    let first = drain()
    let original = try attach(first)
    XCTAssertNil(original.startsAfter)
    for step in 1...3 {
      try Data().write(to: directory.appendingPathComponent("step\(step)"))
      let query = Data("\u{1b}[\(step);4H\u{1b}[6n".utf8)
      try waitFor {
        let frames = pane.scrollback.snapshot
        return turns.publishedCount >= frames.count && frames.flatMap(\.bytes).count >= query.count
          && Data(frames.flatMap(\.bytes)).range(of: query) != nil
      }
    }
    var released = false
    routed.write = { bytes in
      do { try pane.write(bytes) } catch { XCTFail("\(error)") }
      if !released {
        released = true
        pane.hide(renderedThrough: first.ownedThrough ?? original.startsAfter)
        first.cancel()
        pane.hide()
      }
    }
    let firstLimit = Date().addingTimeInterval(3)
    while !released, Date() < firstLimit { try turns.oneTurn() }
    XCTAssertTrue(released)
    XCTAssertEqual(routed.forwarded.count, 1)
    let second = drain()
    let replacement = try attach(second)
    XCTAssertEqual(replacement.startsAfter, first.ownedThrough)
    let limit = Date().addingTimeInterval(3)
    while routed.forwarded.count < 3, Date() < limit { try turns.oneTurn() }
    let expected = Data((1...3).map { "\u{1b}[\($0);4R" }.joined().utf8)
    try waitFor { FileManager.default.fileExists(atPath: directory.appendingPathComponent("answers").path) }
    XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent("answers")), expected)
    XCTAssertEqual(routed.forwarded.map(\.bytes).reduce(Data(), +), expected)
    pane.hide(renderedThrough: second.ownedThrough ?? replacement.startsAfter)
    second.cancel()
  }

  private func key(
    _ type: NSEvent.EventType, _ characters: String, ignoring: String? = nil, keyCode: UInt16,
    flags: NSEvent.ModifierFlags = []
  ) -> NSEvent {
    NSEvent.keyEvent(
      with: type, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
      characters: characters, charactersIgnoringModifiers: ignoring ?? characters, isARepeat: false, keyCode: keyCode)!
  }

  /// Down, then up.
  private func press(
    _ view: TerminalView, _ characters: String, ignoring: String? = nil, keyCode: UInt16, flags: NSEvent.ModifierFlags = []
  ) {
    view.keyDown(with: key(.keyDown, characters, ignoring: ignoring, keyCode: keyCode, flags: flags))
    view.keyUp(with: key(.keyUp, characters, ignoring: ignoring, keyCode: keyCode, flags: flags))
  }

  /// ⟲ The startup queries a CLI sends (CPR, DA, the kitty keyboard flags, a color) are answered by the
  /// view, and the tap reads every answer as the terminal's, not the user's.
  func testTheViewsQueryAnswersAreNotUserInput() {
    let routed = Routed()
    let view = paneView(routed)
    routed.feed(view, "\u{1B}[6n\u{1B}[c\u{1B}[?u\u{1B}]11;?\u{1B}\\")
    XCTAssertGreaterThanOrEqual(routed.forwarded.count, 3, "the real view answered: \(routed.forwarded)")
    XCTAssertTrue(
      routed.forwarded.allSatisfy { $0.kind == .terminalReply },
      "\(routed.forwarded.map { ($0.kind, String(decoding: $0.bytes, as: UTF8.self)) })")
  }

  /// ⟲ (I28) While the view replays frames whose queries the staged pane answered, its answers never
  /// reach the PTY; a query in a newer frame gets exactly one answer.
  func testNoQueryAnswerReachesThePTYDuringTheReplay() {
    let routed = Routed()
    let view = paneView(routed)
    routed.feed(view, isAnswered: true, "\u{1B}[6n")
    routed.feed(view, isAnswered: true, "hello\u{1B}[6n")
    XCTAssertEqual(routed.forwarded.count, 0, "an answer to a replayed query reached the PTY")
    XCTAssertEqual(routed.dropped.count, 2, "the view did answer both replayed queries")
    routed.feed(view, "\u{1B}[6n")
    XCTAssertEqual(routed.forwarded.map(\.kind), [.terminalReply])
    XCTAssertTrue(String(decoding: routed.forwarded[0].bytes, as: UTF8.self).hasSuffix("R"), "a cursor report")
  }

  /// ⟲ (I28, corc4's ruling) The window case on a real view: a cursor query that landed after the
  /// headless terminal's last read but before the view attached is replayed, and the view answers it —
  /// exactly once. A replayed query at or below the bound was answered already: no answer.
  func testAQueryInTheWindowBeforeAttachIsAnsweredOnceByTheView() {
    let routed = Routed()
    let view = paneView(routed)
    let replay = FirstAttachReplay(answeredThrough: 0)
    replay.attaching {
      for sequence: UInt64 in [0, 1] {
        routed.feed(view, isAnswered: replay.isAnswered(sequence), "\u{1B}[6n")
      }
    }
    XCTAssertEqual(routed.dropped.count, 1, "the headless terminal's frame was answered again")
    XCTAssertEqual(routed.forwarded.map(\.kind), [.terminalReply], "the window frame's query went unanswered")
    routed.feed(view, isAnswered: replay.isAnswered(2), "\u{1B}[6n")
    XCTAssertEqual(routed.forwarded.count, 2, "a live query after the attach is answered")
  }

  /// ⟲ Return is an Enter and a letter or Ctrl-W is a key, in the legacy path and in the kitty path
  /// Codex turns on (`CSI > 7 u`: Ctrl-W comes as `CSI 23::119;5 u`, then its release
  /// `CSI 23::119;5:3 u`); a release is never new input.
  func testReturnAndTypedKeysInBothKeyPaths() {
    for isKitty in [false, true] {
      let routed = Routed()
      let view = paneView(routed)
      if isKitty { routed.feed(view, "\u{1B}[>7u") }
      routed.forwarded = []
      press(view, "a", keyCode: 0)
      press(view, "\u{17}", ignoring: "w", keyCode: 13, flags: .control)
      press(view, "\r", keyCode: 36)
      let sent = routed.forwarded.map { String(decoding: $0.bytes, as: UTF8.self) }
      // Text or not, each is a key: lane-rsafe splits text and erase keys out (`ClaudeDraftKeysOnARealViewTests`).
      let keys = routed.forwarded.map(\.kind).filter { $0 != .keyRelease }.map { $0 == .textKey ? .key : $0 }
      XCTAssertEqual(keys, [.key, .key, .enter], "kitty \(isKitty): \(sent)")
      if isKitty {
        XCTAssertTrue(sent.contains { $0.hasPrefix("\u{1B}[") && $0.hasSuffix(";5u") }, "the kitty path is not on: \(sent)")
        XCTAssertTrue(routed.forwarded.contains { $0.kind == .keyRelease }, "no release was reported: \(sent)")
      }
    }
  }

  /// ⟲ (I7) A locked pane drops a real Return; the view's query answers still go through.
  func testALockedPaneDropsARealReturnButAnswersQueries() {
    let routed = Routed()
    let view = paneView(routed)
    routed.router.setLocked(true)
    view.keyDown(with: key(.keyDown, "\r", keyCode: 36))
    routed.feed(view, "\u{1B}[6n")
    XCTAssertEqual(routed.forwarded.map(\.kind), [.terminalReply])
    XCTAssertEqual(routed.dropped, [Data("\r".utf8)])
  }

  // MARK: review-i1b B6 — on a real view

  /// ⟲ After S8C1T (`ESC SP G`) the real view answers with 8-bit C1 controls (`0x9B` for `ESC [`): the
  /// tap still reads the answer as the terminal's, and a locked pane still lets it through.
  func testAnEightBitAnswerIsTheTerminals() {
    let routed = Routed()
    let view = paneView(routed)
    routed.router.setLocked(true)
    routed.feed(view, "\u{1B} G")
    routed.forwarded = []
    routed.feed(view, "\u{1B}[6n")
    XCTAssertEqual(routed.forwarded.map(\.kind), [.terminalReply])
    XCTAssertEqual(routed.forwarded.first?.bytes.first, 0x9B, "SwiftTerm did not answer in 8 bits")
    // The same bytes outside a feed (no frame is fed: a reply's shape alone) read the same.
    var classifier = PaneInputClassifier()
    XCTAssertEqual(routed.forwarded.first.map { classifier.classify($0.bytes) }, .terminalReply)
  }

  /// ⟲ F1 and F4 on a real view, in the legacy path (`ESC O P`) and in the kitty path Codex turns on
  /// (Shift-F1 is `CSI 1;2P`, then its release): each is a key, a locked pane drops it, and a release is
  /// not a press.
  func testFunctionKeysOnARealViewAreKeys() {
    let f1 = "\u{F704}"
    let f4 = "\u{F707}"
    for isKitty in [false, true] {
      let routed = Routed()
      let view = paneView(routed)
      if isKitty { routed.feed(view, "\u{1B}[>7u") }
      routed.forwarded = []
      press(view, f1, keyCode: 122, flags: isKitty ? [.function, .shift] : .function)
      press(view, f4, keyCode: 118, flags: .function)
      let sent = routed.forwarded.map { String(decoding: $0.bytes, as: UTF8.self) }
      XCTAssertEqual(routed.forwarded.map(\.kind).filter { $0 != .keyRelease }, [.key, .key], "kitty \(isKitty): \(sent)")
      if isKitty {
        XCTAssertTrue(sent.contains("\u{1B}[1;2P"), "Shift-F1 is not the kitty form: \(sent)")
      } else {
        XCTAssertEqual(sent, ["\u{1B}OP", "\u{1B}OS"])
      }
      routed.router.setLocked(true)
      routed.forwarded = []
      press(view, f1, keyCode: 122, flags: .function)
      XCTAssertEqual(routed.forwarded.count, 0, "kitty \(isKitty): a locked pane let F1 through")
    }
  }

  /// ⟲ DECSET 1005: a click past column 94 is reported as UTF-8 (longer than X10's six bytes). On a real
  /// view it is the mouse, which a locked pane drops.
  func testAUTF8MouseReportOnARealViewIsTheMouse() {
    let routed = Routed()
    let view = paneView(routed)
    routed.feed(view, "\u{1B}[?1000h\u{1B}[?1005h")
    routed.forwarded = []
    view.getTerminal().sendEvent(buttonFlags: 0, x: 120, y: 3)
    XCTAssertEqual(routed.forwarded.map(\.kind), [.mouse])
    XCTAssertGreaterThan(routed.forwarded.first?.bytes.count ?? 0, 6, "the report is not the UTF-8 form")
    routed.router.setLocked(true)
    view.getTerminal().sendEvent(buttonFlags: 0, x: 120, y: 3)
    XCTAssertEqual(routed.dropped.count, 1, "a locked pane let the click through")
  }
}
