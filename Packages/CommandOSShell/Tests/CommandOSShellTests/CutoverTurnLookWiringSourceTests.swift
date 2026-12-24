import Foundation
import XCTest

/// The App has no test target: a pin of the seam the rotation's last look before its cutover asks (C0b2
/// delta 1, codex-cli 0.161.0: a Codex goal starts the predecessor's next turn on its own right after a
/// turn end). The rule is SessionRotation's (`RotationRun.settleTurn`) over OrchestrationCore's
/// `PaneRotationControl.turnSettle`, tested there; this pins that the App answers it from the pane's own
/// input machine on a drain made now — never the timer's last one — and a stub answering `.settled`
/// would pass every package suite. Comments are removed first.
final class CutoverTurnLookWiringSourceTests: XCTestCase {
  private static let sources = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // CommandOSShellTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // CommandOSShell
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root
    .appendingPathComponent("App/Sources")

  private static func code(_ file: String) throws -> String {
    ToolbarSourcePin.withoutComments(try String(contentsOf: sources.appendingPathComponent(file), encoding: .utf8))
  }

  /// The body of the first `marker` in `code`, from its `{` to the matching `}`, on one line.
  private static func body(after marker: String, in code: String) throws -> String {
    let start = try XCTUnwrap(code.range(of: marker), "no \(marker)")
    let open = try XCTUnwrap(code.range(of: "{", range: start.upperBound..<code.endIndex))
    var depth = 0
    var index = open.lowerBound
    while index < code.endIndex {
      if code[index] == "{" { depth += 1 }
      if code[index] == "}" {
        depth -= 1
        if depth == 0 { return code[open.upperBound..<index].split(whereSeparator: \.isWhitespace).joined(separator: " ") }
      }
      index = code.index(after: index)
    }
    throw XCTSkip("unbalanced braces after \(marker)")
  }

  /// ⟲ The adapter drains the pane's own monitor now, as the injector does, and asks its input machine.
  func testTheLastLookDrainsThePaneNow() throws {
    let adapter = try Self.code("Orchestration/Rotation/RotationPaneSeamsAdapter.swift")
    XCTAssertEqual(
      try Self.body(after: "func turnSettle(pane: UUID, since handoff: HandoffMark) async -> TurnSettle", in: adapter),
      "guard let monitor = await hub.signals.monitor(of: pane) else { return .settled } "
        + "let drained = await monitor.drainForWrite() "
        + "return drained.signals.turnSettle(now: drained.now, since: handoff)")
  }

  /// ⟲ review-install MUST-1: every rotation observation carries the machine's own word on its open turn, so
  /// a full context reported over a running Claude turn never reads as a safe point. A literal `false` here
  /// would pass every package suite.
  func testTheObservationCarriesTheMachinesOpenTurn() throws {
    let service = try Self.code("Orchestration/Rotation/RotationService.swift")
    let observe = try Self.body(
      after: "private func observe(_ pane: AutomationPane, signals: AgentPaneSignals, protectedOperations: [ProtectedOperation], cliHelpers: [ProtectedOperation], stopPhase: [ProtectedOperation])",
      in: service)
    // lane-mark6 item 1: the signals the scan's look read, one read for the tree and the observation.
    XCTAssertTrue(observe.contains("isTurnOpen: signals.machine.isTurnOpen,"), observe)
  }

  /// ⟲ review-install S1: every observation carries the session's teammates, sub-agents and scheduled tasks,
  /// and the look before the cutover reads them again on a drain made now. `.none` in either place would pass
  /// every package suite, and a rotation would end them unasked.
  func testTheSessionsDependentsReachTheRotation() throws {
    let service = try Self.code("Orchestration/Rotation/RotationService.swift")
    let observe = try Self.body(
      after: "private func observe(_ pane: AutomationPane, signals: AgentPaneSignals, protectedOperations: [ProtectedOperation], cliHelpers: [ProtectedOperation], stopPhase: [ProtectedOperation])",
      in: service)
    XCTAssertTrue(
      observe.contains("dependents: signals.machine.dependents, session: signals.session,"),
      observe)
    let adapter = try Self.code("Orchestration/Rotation/RotationPaneSeamsAdapter.swift")
    XCTAssertEqual(
      try Self.body(after: "func dependents(pane: UUID) async -> SessionDependents", in: adapter),
      "guard let monitor = await hub.signals.monitor(of: pane) else { return .none } "
        + "return await monitor.drainForWrite().signals.machine.dependents")
  }
}
