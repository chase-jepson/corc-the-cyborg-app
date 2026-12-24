import Foundation
import XCTest

/// The App has no test target: pins of the Codex screen check's glue (CT-122). The reader and the hold
/// are tested in AgentSignalsCore; SwiftTermContract replays Codex's own output through SwiftTerm and
/// reads it the way `TerminalViewStore.screen(of:)` does. These pin that the App reads the pane's view
/// that way, feeds the cursor tracker the view's own frames, and hands the screen to both verdict paths.
/// Comments are removed before anything is matched.
final class CodexScreenWiringSourceTests: XCTestCase {
  private static let app = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // CommandOSShellTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // CommandOSShell
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root
    .appendingPathComponent("App")

  private static func code(_ path: String) throws -> String {
    ToolbarSourcePin.withoutComments(try String(contentsOf: app.appendingPathComponent(path), encoding: .utf8))
  }

  /// The body of the first `marker` in `code`, from its `{` to the matching `}`.
  private static func body(after marker: String, in code: String) throws -> String {
    let start = try XCTUnwrap(code.range(of: marker), "no \(marker)")
    let open = try XCTUnwrap(code.range(of: "{", range: start.lowerBound..<code.endIndex))
    var depth = 0
    var index = open.lowerBound
    while index < code.endIndex {
      if code[index] == "{" { depth += 1 }
      if code[index] == "}" {
        depth -= 1
        if depth == 0 { return String(code[open.upperBound..<index]) }
      }
      index = code.index(after: index)
    }
    // A pin that can't find its body fails; it never skips (review-cx9 LOW-4).
    throw ToolbarSourcePin.SourceError(message: "unbalanced braces after \(marker)")
  }

  /// ⟲ The store reads the view's live rows, its cursor, the tracker's cursor state, the alternate screen
  /// and whether a frame is half drawn — the reads SwiftTermContract's replay makes — and never makes a
  /// view to do it.
  func testTheStoreReadsTheScreenAsTheReplayDoes() throws {
    let screen = try Self.body(after: "func screen(of id: UUID) -> PaneScreen?", in: try Self.code("Sources/Sessions/TerminalViewStore.swift"))
    XCTAssertTrue(screen.contains("guard let entry = entries[id] else { return nil }"))
    // Each row up to the terminal's width (blocker 4): the one reading SwiftTermContract's replays use.
    XCTAssertTrue(screen.contains("let rows = TerminalScreenRows.rows(of: terminal)"))
    XCTAssertFalse(screen.contains("translateToString"), "the rows are read by TerminalScreenRows only")
    XCTAssertTrue(screen.contains("terminal.getCursorLocation()"))
    XCTAssertTrue(screen.contains("isCursorVisible: entry.coordinator.isCursorVisible"))
    XCTAssertTrue(screen.contains("isAlternateScreen: terminal.isCurrentBufferAlternate"))
    XCTAssertTrue(screen.contains("isRedrawing: terminal.synchronizedOutputActive"))
    XCTAssertFalse(screen.contains("view(for:"))
  }

  /// ⟲ The coordinator feeds the cursor tracker every frame it feeds the view, right after it, on the
  /// same thread: the tracker's state is the view's.
  func testTheCursorTrackerTakesTheViewsOwnFrames() throws {
    let feed = try Self.body(after: "private func feed(_ bytes: ArraySlice<UInt8>, isAnswered: Bool)", in: try Self.code("Sources/Sessions/TerminalViewStore.swift"))
    let view = try XCTUnwrap(feed.range(of: "terminalView.feed(byteArray: bytes)"))
    let tracker = try XCTUnwrap(feed.range(of: "cursor = cursor.feeding(bytes)"))
    XCTAssertLessThan(view.lowerBound, tracker.lowerBound)
  }

  /// ⟲ lane-prec: every look carries the view's own facts for the record of a held write (`ViewFacts`): its
  /// size and its PTY's, SwiftTerm's top visible row and its `yBase` (the line count less the rows), whether
  /// it has the keyboard, and its feed (`ViewFeed`): each frame counted as handed in the read thread's sink
  /// before the hop to the main queue, and as taken in `feed` after the view took it — or when the view is
  /// gone — so frames in flight are counted at the look.
  func testTheStoreGivesEachLookTheViewsFacts() throws {
    let store = try Self.code("Sources/Sessions/TerminalViewStore.swift")
    let screen = try Self.body(after: "func screen(of id: UUID) -> PaneScreen?", in: store)
    XCTAssertTrue(screen.contains("view: entry.coordinator.viewFacts(of: entry.view))"))
    let facts = try Self.body(after: "func viewFacts(of view: TerminalView) -> ViewFacts", in: store)
    XCTAssertTrue(facts.contains("let pty = pane.session.windowSize()"))
    XCTAssertTrue(facts.contains("ViewFacts.lineCount(atLeast: terminal.rows) { terminal.bufferLine(atRow: $0) != nil }"))
    XCTAssertTrue(facts.contains("columns: terminal.cols, rows: terminal.rows"))
    XCTAssertTrue(facts.contains("topVisibleRow: terminal.getTopVisibleRow(), bufferBase: lineCount - terminal.rows"))
    XCTAssertTrue(facts.contains("feed: frames.snapshot(at: ProcessInfo.processInfo.systemUptime), focus: focus"))
    XCTAssertTrue(facts.contains("isFirstResponder: view.window?.firstResponder === view, isWindowKey: view.window?.isKeyWindow ?? false"))
    XCTAssertTrue(facts.contains("isAppActive: NSApp.isActive, isFocusReporting: cursor.isFocusReporting"))
    let attach = try Self.body(after: "func attach(to view: TerminalView, answeredThrough: UInt64? = nil)", in: store)
    let handed = try XCTUnwrap(attach.range(of: "frames.handed(at: ProcessInfo.processInfo.systemUptime)")).lowerBound
    let hop = try XCTUnwrap(attach.range(of: "DispatchQueue.main.async")).lowerBound
    XCTAssertLessThan(handed, hop, "a frame is counted as handed before the hop")
    let feed = try Self.body(after: "private func feed(_ bytes: ArraySlice<UInt8>, isAnswered: Bool)", in: store)
    XCTAssertTrue(feed.contains("guard let terminalView else { return frames.took(bytes: 0, at: ProcessInfo.processInfo.systemUptime) }"))
    // CX3, L3: and with its number, in the same main-queue block, so a look can't come between: a Codex CR's last look needs it.
    let noted = try Self.body(after: "private func noteFed(_ frame: FedFrame)", in: store)
    XCTAssertTrue(noted.contains("frames.tookFrame(sequence: frame.sequence)"))
    let order = ["terminalView.feed(byteArray: bytes)", "frames.took(bytes: bytes.count, at: ProcessInfo.processInfo.systemUptime)"]
    let positions = try order.map { try XCTUnwrap(feed.range(of: $0), "no \($0)").lowerBound }
    XCTAssertEqual(positions, positions.sorted())
  }

  /// ⟲ Both verdict paths read the screen: the injector's pane before each write, and the service's
  /// verdict (Deliver Now, the message seams, the rotation's observation) for a Codex pane, with what the
  /// pane knows of its thread: a sub-agent seen, and the thread's own name (review-cx9 MUST-1, MUST-A).
  func testBothVerdictPathsReadTheScreen() throws {
    let injector = try Self.code("Sources/Orchestration/Signals/PaneInjector.swift")
    XCTAssertTrue(injector.contains("screen: { [signals] in await signals.screen(of: pane) })"))
    let service = try Self.code("Sources/Orchestration/Signals/AgentSignalsService.swift")
    let verdict = try Self.body(after: "func verdict(pane: UUID, kind: WriteKind", in: service)
    XCTAssertTrue(verdict.contains("current.signals.provider == .codex"))
    XCTAssertTrue(verdict.contains("let thread = current.signals.codexThread"))
    XCTAssertTrue(verdict.contains("monitor.readingCodexScreen(CodexScreenReader.read(screen(of: pane), thread: thread))"))
    XCTAssertTrue(verdict.contains("codexScreen: codexScreen,"))
    let screen = try Self.body(after: "func screen(of pane: UUID) -> PaneScreen?", in: service)
    XCTAssertEqual(screen.trimmingCharacters(in: .whitespacesAndNewlines), "TerminalViewStore.shared.screen(of: pane)")
  }

  /// ⟲ #89: every look at a Codex screen in the App reads through the pane's thread, so the label rule counts this launch's sub-agents and the cut row's rule every one, in one place
  /// (`CodexScreenReader.read(_:thread:)`). Mutant: a call that passes the facts by hand, as each did before.
  func testEveryCodexScreenReadGoesThroughTheThread() throws {
    let sources = Self.app.appendingPathComponent("Sources")
    let paths = try XCTUnwrap(FileManager.default.subpaths(atPath: sources.path)).filter { $0.hasSuffix(".swift") }
    let byHand = try paths.filter { try Self.code("Sources/" + $0).contains("hasHadSubAgent:") }
    XCTAssertEqual(byHand, [])
    let service = try Self.code("Sources/Orchestration/Signals/AgentSignalsService.swift")
    XCTAssertEqual(service.components(separatedBy: "thread: thread").count - 1, 4, "the verdict's read and look, the tick's read, the rotation's look")
  }

  /// ⟲ CX3 (#58), the screen watch: each tick looks at every Codex pane's screen for an approval overlay, on the main actor, before its
  /// poll goes off the main thread: so the overlay's signal comes with that poll. A Claude or shell pane's is never read.
  func testEachTickLooksAtEveryCodexPanesOverlay() throws {
    let service = try Self.code("Sources/Orchestration/Signals/AgentSignalsService.swift")
    let tick = try Self.body(after: "private func tick()", in: service)
    let look = try XCTUnwrap(tick.range(of: "lookAtCodexOverlays()")).lowerBound
    let hop = try XCTUnwrap(tick.range(of: "queue.async")).lowerBound
    XCTAssertLessThan(look, hop, "the look runs on the main actor, before the hop")
    let watch = try Self.body(after: "private func lookAtCodexOverlays()", in: service)
    XCTAssertTrue(watch.contains("for monitor in monitors.all where monitor.isCodex"))
    XCTAssertTrue(watch.contains("monitor.noteCodexLook(CodexOverlayLook(on: shown))"))
  }

  /// ⟲ A5 (CX6): each tick counts how long a Codex pane's input box has been out of sight, with no write waiting, and the service's
  /// verdict reads the screen through that count, as the injector's own drain does (tested in AgentSignalsCore).
  func testTheBoxWatchCountsAtEveryTickAndEveryVerdict() throws {
    let service = try Self.code("Sources/Orchestration/Signals/AgentSignalsService.swift")
    let watch = try Self.body(after: "private func lookAtCodexOverlays()", in: service)
    XCTAssertTrue(watch.contains("_ = monitor.readingCodexScreen(CodexScreenReader.read(shown, thread: thread))"))
    let verdict = try Self.body(after: "func verdict(pane: UUID, kind: WriteKind", in: service)
    XCTAssertTrue(verdict.contains("monitor.readingCodexScreen(CodexScreenReader.read(screen(of: pane),"))
  }

  /// ⟲ CX3, D1: each key of a Codex pane carries its own look, read before the key is recorded, so before its bytes reach the PTY. Nothing
  /// else may make a key a dialog key. A Claude or shell pane's key reads nothing: it changes in nothing (D7).
  func testEachCodexKeyCarriesItsOwnLook() throws {
    let service = try Self.code("Sources/Orchestration/Signals/AgentSignalsService.swift")
    let tap = try Self.body(after: "func pane(_ id: UUID, willReceive input: PaneInputKind)", in: service)
    let look = try XCTUnwrap(tap.range(of: "let codexLook = monitors.monitor(of: id)?.isCodex == true ? CodexOverlayLook(on: screen(of: id)) : nil"))
    let record = try XCTUnwrap(tap.range(of: "monitors.recordUserInput(pane: id,"))
    XCTAssertLessThan(look.lowerBound, record.lowerBound)
    XCTAssertTrue(tap.contains("codexLook: codexLook)"))
  }
}
