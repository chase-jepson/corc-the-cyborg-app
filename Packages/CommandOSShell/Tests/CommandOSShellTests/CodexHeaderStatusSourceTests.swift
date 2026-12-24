import Foundation
import XCTest

/// The App has no runtime test target. Pin the path from a positive Codex screen read to the cell
/// header; `PaneStatusClassifierTests` cover its activity fallback and exit precedence.
final class CodexHeaderStatusSourceTests: XCTestCase {
  private static let sources = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .appendingPathComponent("App/Sources")

  private func code(_ path: String) throws -> String {
    ToolbarSourcePin.withoutComments(try String(contentsOf: Self.sources.appendingPathComponent(path), encoding: .utf8))
  }

  func testVisibleCodexWaitReachesCellHeader() throws {
    let signals = try code("Orchestration/Signals/AgentSignalsService.swift")
    XCTAssertTrue(signals.contains("CodexHeaderWait.isWaiting("))
    XCTAssertTrue(signals.contains("on: screen(of: pane), thread: signals.codexThread, state: state,"))
    XCTAssertTrue(signals.contains("turnSettle: signals.machine.turnSettle(now: monitor.now())"))

    let presenter = try code("Orchestration/Context/PaneAutomationPresenter.swift")
    XCTAssertTrue(presenter.contains("snapshot.provider == .codex"))
    XCTAssertTrue(presenter.contains("hub.signals.isCodexVisiblyAwaitingInput(pane: pane, state: snapshot.state)"))

    let grid = try code("Sessions/SessionGridView.swift")
    XCTAssertTrue(grid.contains("status: grid.status(of: pane, visiblyAwaitingInput: presenter?.isVisiblyAwaitingInput(pane.id) ?? false)"))
    XCTAssertTrue(try code("Sessions/SessionGridModel.swift").contains("PaneStatusClassifier.headerStatus("))
  }
}
