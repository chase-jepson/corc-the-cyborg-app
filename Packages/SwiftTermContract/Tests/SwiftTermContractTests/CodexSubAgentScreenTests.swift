import AgentSignalsCore
import Foundation
import SwiftTerm
import TerminalTheming
import XCTest

/// CT-122 against SwiftTerm itself. Codex 0.161.0's own output, from lane-cx9's zero-spend capture
/// (`Fixtures/codex-0161-subagent.pty`: the real TUI, a local mock model, one spawned sub-agent; 120x40
/// throughout), replays into a SwiftTerm terminal of that size. At each captured screen:
/// - the rows, read as the App reads its view (`TerminalViewStore.screen(of:)`: `TerminalScreenRows` — each
///   row up to the terminal's width —, `getCursorLocation()`, `synchronizedOutputActive`), match pyte's render
///   of the same moment in AgentSignalsCore's fixture (`codex/cx9-subagent-screens.txt`);
/// - `CursorVisibilityTracker`, fed the same bytes, agrees with SwiftTerm's own cursor state;
/// - Codex is on the alternate screen, no frame is half drawn (`synchronizedOutputActive`), and the reader
///   says what the capture showed — after the spawn with the fact the pane's rollout gives (review-cx9).
///
/// The same for lane-cx10's capture of the effort-tier animation (`Fixtures/codex-0161-effort-animation.pty`,
/// review-cx9 DELTA 4): Ultra picked in `/model` in a titled session, 120x40, frame by frame.
final class CodexSubAgentScreenTests: XCTestCase {
  private struct Points: Decodable {
    struct Point: Decodable {
      let screen: String
      let offset: Int
    }

    let columns: Int
    let rows: Int
    let points: [Point]
  }

  /// The screens from before the spawn: the session has had no second thread yet.
  private static let beforeTheSpawn: Set<String> = ["main-one-conversation-idle", "main-one-conversation-working"]

  private static let expected: [String: CodexScreenReading] = [
    "main-one-conversation-idle": .mainConversation,
    "main-one-conversation-working": .mainConversation,
    "main-labeled-idle": .mainConversation,
    "main-slash-popup": .mainConversation,
    "picker-open": .cannotTell(.inputBoxHidden),
    "picker-subagent-row": .cannotTell(.inputBoxHidden),
    "subagent-working": .subAgent(label: "`/root/cx9_sub`"),
    "subagent-idle": .subAgent(label: "`/root/cx9_sub`"),
    "subagent-draft": .subAgent(label: "`/root/cx9_sub`"),
    "subagent-shortcuts": .subAgent(label: "`/root/cx9_sub`"),
    "subagent-esc-hint": .subAgent(label: "`/root/cx9_sub`"),
  ]

  private static func fixture(_ name: String) throws -> Data {
    let root = try XCTUnwrap(Bundle.module.resourceURL)
    return try Data(contentsOf: root.appendingPathComponent("Fixtures").appendingPathComponent(name))
  }

  /// The effort animation's screens and what the reader says of each: the titled main conversation by its
  /// own name, every frame whose row moved as Codex animating its status line (review-cx9 DELTA 4). The
  /// first frame and the fade-in fit the width: whole rows, read alone as main — the verdict holds them for
  /// a moment after the owner's key (AgentSignalsCore `CodexEffortAnimationTests`).
  private static let effortAnimation: [String: CodexScreenReading] = [
    "main-titled-120": .mainConversation,
    "ultra-scroll-out-start-120": .mainConversation,
    "ultra-scroll-out-shifted-120": .cannotTell(.statusLineMoving),
    "ultra-scroll-out-cut-120": .cannotTell(.statusLineMoving),
    "ultra-label-spread-120": .cannotTell(.statusLineMoving),
    "ultra-label-120": .cannotTell(.statusLineMoving),
    "ultra-fade-in-120": .mainConversation,
    "main-ultra-120": .mainConversation,
  ]

  /// pyte's rows of each captured screen, from AgentSignalsCore's fixture `name` (`NN|text`, trailing
  /// spaces trimmed).
  private static func pyteRows(_ name: String = "cx9-subagent-screens.txt") throws -> [String: [String]] {
    let path = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()  // SwiftTermContractTests
      .deletingLastPathComponent()  // Tests
      .deletingLastPathComponent()  // SwiftTermContract
      .deletingLastPathComponent()  // Packages
      .appendingPathComponent("AgentSignalsCore/Tests/AgentSignalsCoreTests/Fixtures/codex")
      .appendingPathComponent(name)
    var screens: [String: [String]] = [:]
    var name: String?
    for row in try String(contentsOf: path, encoding: .utf8).components(separatedBy: "\n") {
      if row.hasPrefix("===== ") {
        name = String(row.dropFirst(6).prefix { $0 != ":" })
        screens[name ?? ""] = []
      } else if row.hasPrefix("cursor: ") {
        name = nil
      } else if let current = name, row.count >= 3, row.dropFirst(2).first == "|" {
        screens[current, default: []].append(String(row.dropFirst(3)))
      }
    }
    return screens
  }

  /// ⟲ The whole captured run, screen by screen.
  func testCodexOutputReadsThroughSwiftTermAsCaptured() throws {
    let bytes = [UInt8](try Self.fixture("codex-0161-subagent.pty"))
    let points = try JSONDecoder().decode(Points.self, from: try Self.fixture("codex-0161-subagent-points.json"))
    let pyte = try Self.pyteRows()
    XCTAssertEqual(Set(points.points.map(\.screen)), Set(Self.expected.keys))
    let screen = HeadlessCodexScreen(columns: points.columns, rows: points.rows)
    var fed = 0
    for point in points.points {
      screen.feed(bytes[fed..<point.offset])
      fed = point.offset
      let read = screen.paneScreen()
      XCTAssertEqual(read.rows, try XCTUnwrap(pyte[point.screen]), point.screen)
      XCTAssertEqual(read.isCursorVisible, screen.isCursorShownBySwiftTerm, point.screen)
      XCTAssertTrue(read.isAlternateScreen, point.screen)
      XCTAssertFalse(read.isRedrawing, point.screen)
      let hasHadSubAgent = !Self.beforeTheSpawn.contains(point.screen)
      XCTAssertEqual(
        CodexScreenReader.read(read, hasHadSubAgent: hasHadSubAgent, threadName: nil), Self.expected[point.screen],
        point.screen)
    }
  }

  /// ⟲ The effort-tier animation, frame by frame: SwiftTerm draws each frame as pyte did — the moved rows
  /// keep their leading spaces, a row cut at the last column stays cut — and the reader says the same.
  func testTheEffortAnimationReadsThroughSwiftTermAsCaptured() throws {
    let bytes = [UInt8](try Self.fixture("codex-0161-effort-animation.pty"))
    let points = try JSONDecoder().decode(
      Points.self, from: try Self.fixture("codex-0161-effort-animation-points.json"))
    let pyte = try Self.pyteRows("cx10-effort-animation-screens.txt")
    XCTAssertEqual(points.points.map(\.screen).count, Self.effortAnimation.count)
    XCTAssertEqual(Set(points.points.map(\.screen)), Set(Self.effortAnimation.keys))
    let screen = HeadlessCodexScreen(columns: points.columns, rows: points.rows)
    var fed = 0
    for point in points.points {
      screen.feed(bytes[fed..<point.offset])
      fed = point.offset
      let read = screen.paneScreen()
      XCTAssertEqual(read.rows, try XCTUnwrap(pyte[point.screen]), point.screen)
      XCTAssertEqual(read.isCursorVisible, screen.isCursorShownBySwiftTerm, point.screen)
      XCTAssertTrue(read.isAlternateScreen, point.screen)
      XCTAssertFalse(read.isRedrawing, point.screen)
      XCTAssertEqual(
        CodexScreenReader.read(read, hasHadSubAgent: false, threadName: "Fix the login bug"),
        Self.effortAnimation[point.screen], point.screen)
    }
    XCTAssertEqual(fed, bytes.count)
  }
}

/// A pane's terminal as the App holds it, with no view: SwiftTerm's engine, and the cursor tracker fed
/// the same bytes in the same order (`PaneTerminalCoordinator.feed`).
private final class HeadlessCodexScreen: TerminalDelegate {
  private var terminal: Terminal!
  private var tracker = CursorVisibilityTracker()
  /// SwiftTerm's own cursor state, from its `showCursor` / `hideCursor` calls.
  private(set) var isCursorShownBySwiftTerm = true

  init(columns: Int, rows: Int) {
    terminal = Terminal(delegate: self, options: TerminalOptions(cols: columns, rows: rows))
  }

  func feed(_ bytes: ArraySlice<UInt8>) {
    terminal.feed(buffer: bytes)
    tracker = tracker.feeding(bytes)
  }

  /// The screen as `TerminalViewStore.screen(of:)` reads it.
  func paneScreen() -> PaneScreen {
    let rows = TerminalScreenRows.rows(of: terminal)
    let cursor = terminal.getCursorLocation()
    return PaneScreen(
      rows: rows, cursorRow: cursor.y, cursorColumn: cursor.x, isCursorVisible: tracker.isCursorVisible,
      isAlternateScreen: terminal.isCurrentBufferAlternate, isRedrawing: terminal.synchronizedOutputActive)
  }

  func showCursor(source: Terminal) { isCursorShownBySwiftTerm = true }
  func hideCursor(source: Terminal) { isCursorShownBySwiftTerm = false }
  func send(source: Terminal, data: ArraySlice<UInt8>) {}
}
