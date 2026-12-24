import Foundation
import XCTest

/// The App has no test target: pins of #89's glue. A Codex agent pane gets its terminal view when it starts, off window (`PaneViewStart`, SessionPaneCore); a Claude pane and a shell pane make theirs at
/// their first mount, as before. What the view does with no window is tested on real views and Codex's own bytes in SwiftTermContract and TerminalTheming. Comments are removed before anything is matched.
final class OffWindowViewSourceTests: XCTestCase {
  private static let app = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // CommandOSShellTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // CommandOSShell
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root
    .appendingPathComponent("App/Sources")

  private static let store = "Sessions/TerminalViewStore.swift"
  private static let launcher = "Orchestration/AgentLauncher.swift"
  private static let successor = "Orchestration/AgentLauncher+Successor.swift"

  private static func code(_ path: String) throws -> String {
    ToolbarSourcePin.withoutComments(try String(contentsOf: app.appendingPathComponent(path), encoding: .utf8))
  }

  /// The body of the first `marker` in `code`, from its `{` to the matching `}`.
  private static func body(after marker: String, in code: String) throws -> String {
    let start = try XCTUnwrap(code.range(of: marker), "no \(marker)")
    let open = try XCTUnwrap(code.range(of: "{", range: start.upperBound..<code.endIndex))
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
    throw ToolbarSourcePin.SourceError(message: "unbalanced braces after \(marker)")
  }

  /// Every App source file that holds `text`, by its path under App/Sources.
  private static func files(holding text: String) throws -> [String] {
    let paths = try XCTUnwrap(FileManager.default.subpaths(atPath: app.path))
    return try paths.filter { $0.hasSuffix(".swift") }.filter { try code($0).contains(text) }.sorted()
  }

  /// ⟲ One path for a launch, a Relaunch, a Resume and a restore: all of them run `start`, and it asks for the view on the main queue. Mutant: the view comes at mount again.
  func testEveryStartOfAPaneAsksForItsViewOnTheMainQueue() throws {
    let start = try Self.body(after: "private func start(\n    subscription: Subscription", in: try Self.code(Self.launcher))
    let hop = try XCTUnwrap(start.range(of: "DispatchQueue.main.async"))
    let ask = try XCTUnwrap(start.range(of: "makeViewAtStart(of: id, provider: subscription.provider)"))
    XCTAssertLessThan(hop.lowerBound, ask.lowerBound)
    let made = try XCTUnwrap(start.range(of: "tracker.record(record)"))
    XCTAssertLessThan(made.lowerBound, hop.lowerBound, "the pane is registered and recorded by then")
  }

  /// ⟲ The rule decides, and only a shown pane gets a view: a closed pane doesn't, and a staged one doesn't (`pane(_:)` lists neither). Mutant: no rule, so a Claude pane gets one too.
  func testTheRuleDecidesAndOnlyAShownPaneGetsAView() throws {
    let make = try Self.body(after: "func makeViewAtStart(of id: UUID, provider: Provider)", in: try Self.code(Self.successor))
    XCTAssertTrue(make.contains("guard PaneViewStart.comesWithThePane(provider: provider), let pane = pane(id) else { return }"))
    XCTAssertTrue(make.contains("TerminalViewStore.shared.startOffWindow(pane)"))
  }

  /// ⟲ Item 2. An adopted successor gets its view at adopt: after its headless terminal stopped and its replay's bound went to the store, and in the one main-actor step that shows it. A staged pane gets none.
  /// The view's first attach then takes that bound, whenever it comes. Mutants: a view at staging; a view before the bound.
  func testAnAdoptedSuccessorGetsItsViewAfterItsBound() throws {
    let code = try Self.code(Self.successor)
    let adopt = try Self.body(after: "public func adopt(_ successor: SuccessorHandle, replacing predecessor: AgentRef) async -> AdoptOutcome", in: code)
    let bound = try XCTUnwrap(adopt.range(of: "replay.dropQueryAnswersInFirstReplay(of: record.id, throughSequence: bound)"))
    let shown = try XCTUnwrap(adopt.range(of: "show(record, replacing: staged.predecessorPaneID)"))
    XCTAssertLessThan(bound.lowerBound, shown.lowerBound)
    let show = try Self.body(after: "private func show(_ record: AgentSessionRecord, replacing predecessorPaneID: UUID) -> Bool", in: code)
    let taken = try XCTUnwrap(show.range(of: "staging.take(record.id)"))
    let view = try XCTUnwrap(show.range(of: "makeViewAtStart(of: record.id, provider: record.subscription.provider)"))
    XCTAssertLessThan(taken.lowerBound, view.lowerBound, "out of staging first: `pane(_:)` lists no staged pane")
    XCTAssertFalse(try Self.body(after: "private func startStaged(", in: code).contains("makeViewAtStart"))
    XCTAssertFalse(try Self.body(after: "public func launch(_ request: SuccessorLaunchRequest) async throws -> SuccessorHandle", in: code).contains("makeViewAtStart"))
    let store = try Self.code(Self.store)
    let makeView = try Self.body(after: "private func makeView(for pane: SessionPane, cells: (columns: Int, rows: Int)?) -> TerminalView", in: store)
    XCTAssertTrue(makeView.contains("coordinator.attach(to: view, answeredThrough: firstReplays.take(pane.id))"))
  }

  /// ⟲ Item 1. The view holds the PTY's own size, read from the PTY, and nothing there sets a frame or a window or tells the PTY anything. Mutants: no size; a frame at start.
  func testTheViewHoldsThePTYsSizeAndGetsNoFrame() throws {
    let store = try Self.code(Self.store)
    let start = try Self.body(after: "func startOffWindow(_ pane: SessionPane)", in: store)
    XCTAssertTrue(start.contains("guard entries[pane.id] == nil else { return }"), "a mounted pane keeps its view")
    XCTAssertTrue(start.contains("let size = pane.session.windowSize()"))
    XCTAssertTrue(start.contains("_ = makeView(for: pane, cells: size.map { (columns: Int($0.columns), rows: Int($0.rows)) })"))
    for word in ["frame", "resize", "addsubview", "view.window"] { XCTAssertFalse(start.lowercased().contains(word), word) }
    let makeView = try Self.body(after: "private func makeView(for pane: SessionPane, cells: (columns: Int, rows: Int)?) -> TerminalView", in: store)
    XCTAssertTrue(makeView.contains("TerminalMetrics.preferences.makeTerminalView(cells: cells)"))
    for word in ["setFrameSize", ".frame", "resize(", "addSubview", "getTerminal().resize"] { XCTAssertFalse(makeView.contains(word), word) }
    // The mount's own path: today's view, with no cells.
    XCTAssertTrue(try Self.body(after: "func view(for pane: SessionPane) -> TerminalView", in: store).contains("entries[pane.id]?.view ?? makeView(for: pane, cells: nil)"))
  }

  /// ⟲ Item 6. Who makes a view: a mount, by `view(for:)`, and `makeViewAtStart`, by the rule. Nothing else, so a Claude pane or a shell pane still makes none before it mounts.
  func testOnlyAMountAndTheRuleMakeAView() throws {
    XCTAssertEqual(try Self.files(holding: ".view(for: pane)"), ["Sessions/SessionTerminalView.swift"])
    XCTAssertEqual(try Self.files(holding: "startOffWindow("), [Self.successor, Self.store].sorted())
    XCTAssertEqual(try Self.files(holding: "makeTerminalView("), [Self.store])
  }

  /// ⟲ The words' glue: a launch knows it resumed a conversation, the recipient's status hears it, and `list_sessions` reads the pane's idle box. Mutants: each line gone, so a relaunched pane says "first turn" or "starting" again.
  func testTheWordsReachTheirFacts() throws {
    XCTAssertTrue(try Self.body(after: "private func start(\n    subscription: Subscription", in: try Self.code(Self.launcher)).contains("resumesConversation: launch.isResume"))
    XCTAssertTrue(try Self.code("Orchestration/Messaging/MessagingSeams.swift").contains("hasEarlierTurns: pane.resumesConversation"))
    XCTAssertTrue(
      try Self.body(after: "private func statusWords(pane: UUID) -> String", in: try Self.code("Orchestration/Messaging/MessagingService+Actions.swift"))
        .contains("MessagingText.statusWords(hub.signals.snapshots[pane]?.state, isIdleBoxShown: hub.signals.isCodexIdleBoxShown(pane: pane))"))
    XCTAssertTrue(
      try Self.body(after: "func isCodexIdleBoxShown(pane: UUID) -> Bool", in: try Self.code("Orchestration/Signals/AgentSignalsService.swift"))
        .contains("return codexBox(pane: pane, monitor: monitor).box == .empty"))
  }

  /// ⟲ Item 3. `window(of:)` stays the view's own window, so it stays nil off window, and every reader of it treats nil as before: a pane with no view read nil too.
  func testAViewOffWindowHasNoWindowToReport() throws {
    let store = try Self.code(Self.store)
    XCTAssertEqual(
      try Self.body(after: "func window(of id: UUID) -> NSWindow?", in: store).trimmingCharacters(in: .whitespacesAndNewlines), "entries[id]?.view.window")
    XCTAssertEqual(
      try Self.body(after: "func terminal(of id: UUID) -> NSView?", in: store).trimmingCharacters(in: .whitespacesAndNewlines), "entries[id]?.view")
    // Its only reader outside the grid: Show Pane brings the window forward, or does nothing.
    let focus = try Self.code("Orchestration/LimitWatch/LimitWatchPaneFocus.swift")
    XCTAssertTrue(focus.contains("guard let window = TerminalViewStore.shared.window(of: pane), let terminal = TerminalViewStore.shared.terminal(of: pane)"))
    // The bubble's "is waiting for you" reads the alert policy, by the pane's activity and the grid's layout: never a view.
    let alerts = try Self.code("Sessions/WaitingAlertMonitor.swift")
    XCTAssertTrue(alerts.contains("GridReport(drawn: DrawnPanes(layout: $0.layout, isScrolling: $0.isScrolling), atNanos: gridShownAtNanos)"))
    XCTAssertFalse(alerts.contains("terminal(of:"))
    XCTAssertFalse(alerts.contains("screen(of:"))
  }
}
