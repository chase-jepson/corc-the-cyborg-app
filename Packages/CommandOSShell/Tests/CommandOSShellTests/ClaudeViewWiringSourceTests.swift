import Foundation
import XCTest

/// The App has no test target: pins of the Claude view check's glue (cl5a, PQ-3). The reader and the hold are tested
/// in AgentSignalsCore (`ClaudeViewReaderTests`; the injector's own drain in `ClaudePasteEchoMonitorTests`). These pin
/// that the service's verdict — Deliver Now, the message seams, the rotation's observation — reads which conversation a
/// Claude pane shows from the same screen the Codex check reads, and hands it to the machine. Comments are removed
/// before anything is matched.
final class ClaudeViewWiringSourceTests: XCTestCase {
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
    throw ToolbarSourcePin.SourceError(message: "unbalanced braces after \(marker)")
  }

  /// ⟲ The service's verdict reads which conversation a Claude pane shows from the pane's own screen (none: no view,
  /// the main one), with the pane's own signals — its agents and its version (review-cl5d MUST-1, LOW-3) — and passes
  /// it in the verdict's context; a Codex pane's is never read. The injector's drain reads
  /// the same screen (`screen: { [signals] in await signals.screen(of: pane) }`, pinned in
  /// `CodexScreenWiringSourceTests`).
  func testTheServiceVerdictReadsWhichClaudeConversationShows() throws {
    let service = try Self.code("Sources/Orchestration/Signals/AgentSignalsService.swift")
    let verdict = try Self.body(after: "func verdict(pane: UUID, kind: WriteKind", in: service)
    XCTAssertTrue(
      verdict.contains(
        "let claudeView = current.signals.provider == .claude ? ClaudeViewReader.read(screen(of: pane), of: current.signals) : nil"))
    XCTAssertTrue(verdict.contains("claudeView: claudeView,"))
    let read = try XCTUnwrap(verdict.range(of: "let claudeView =")).lowerBound
    let context = try XCTUnwrap(verdict.range(of: "let context = VerdictContext(")).lowerBound
    let decided = try XCTUnwrap(verdict.range(of: "injectionVerdict(for: kind, now: now, context: context)")).lowerBound
    XCTAssertLessThan(read, context)
    XCTAssertLessThan(context, decided)
    let injector = try Self.code("Sources/Orchestration/Signals/PaneInjector.swift")
    XCTAssertTrue(injector.contains("screen: { [signals] in await signals.screen(of: pane) })"))
  }
}
