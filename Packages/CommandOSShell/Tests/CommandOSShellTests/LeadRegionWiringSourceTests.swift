import Foundation
import XCTest

/// The App has no test target: pins of the region rule's glue (cl5b). The fold, the reading and the rule are tested in
/// AgentSignalsCore (`ClaudeLeadRegionTests`, `ClaudeLeadRegionWatchTests`, `ClaudeRegionRuleTests`), the input
/// classification in SessionPaneCore (`PaneScrollInputTests`) and OrchestrationCore (`LeadRegionInputTests`), the
/// whole path over fake CLIs in OrchestrationCore (`MessagingRegionRuleTests`, `ClaudeRegionRuleRotationTests`). These
/// pin that the App keeps one lead region per pane's view, folds a look after each main-queue turn of frames and at
/// every screen read in the same hop, notes every write that may scroll — the owner's and CommandOS's injector's — and
/// that both verdict paths read it. Comments are removed before anything is matched.
final class LeadRegionWiringSourceTests: XCTestCase {
  private static let app = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // CommandOSShellTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // CommandOSShell
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root
    .appendingPathComponent("App")

  private static let store = "Sources/Sessions/TerminalViewStore.swift"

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

  /// ⟲ review-cl5d S2: every screen read folds a look into the pane's lead region in the same main-actor hop, through
  /// the newest frame the view took, stamped with its read time — and the read carries the region out.
  func testEveryScreenReadFoldsTheLeadRegionInTheSameHop() throws {
    let code = try Self.code(Self.store)
    let screen = try Self.body(after: "func screen(of id: UUID) -> PaneScreen?", in: code)
    XCTAssertTrue(screen.contains("return entry.coordinator.withLeadRegion(on: screen)"))
    let fold = try Self.body(after: "func withLeadRegion(on screen: PaneScreen) -> PaneScreen", in: code)
    XCTAssertTrue(fold.contains("if isLookDue, let fed = fedFrame {"))
    XCTAssertTrue(fold.contains("region = region.looking(at: screen, session: fed.session, fedThrough: fed.sequence, at: fed.readAt())"))
    XCTAssertTrue(fold.contains("isLookDue = screen.isRedrawing"), "a half-drawn look leaves the look due")
    XCTAssertTrue(fold.contains("return screen.with(leadRegion: region.snapshot)"))
    let readAt = try Self.body(after: "func readAt() -> Date", in: code)
    XCTAssertTrue(readAt.contains("let now = PaneClock.nowNanos()"), "the monitor's wall clock for the same frame")
  }

  /// ⟲ Each frame the view takes notes its PTY session, number and read time — after the view took it — and one look
  /// per main-queue turn of frames reads the screen, so a change that comes and goes between reads is still seen — for a
  /// watched Claude pane only (review-cl5b L3). Off the alternate screen the look is folded unread: no lead rows there
  /// (`ClaudeLeadRegion`).
  func testEveryFedFrameSchedulesOneLook() throws {
    let code = try Self.code(Self.store)
    let attach = try Self.body(after: "func attach(to view: TerminalView, answeredThrough: UInt64? = nil)", in: code)
    XCTAssertTrue(attach.contains("let fed = FedFrame(session: frame.sessionID, sequence: frame.sequence, nanos: frame.monotonicNanoseconds)"))
    let feed = try XCTUnwrap(attach.range(of: "self?.feed(bytes, isAnswered: isAnswered)")).lowerBound
    let noted = try XCTUnwrap(attach.range(of: "self?.noteFed(fed)")).lowerBound
    XCTAssertLessThan(feed, noted)
    let note = try Self.body(after: "private func noteFed(_ frame: FedFrame)", in: code)
    XCTAssertTrue(note.contains("isLookDue = true"))
    XCTAssertTrue(note.contains("guard !isLookScheduled else { return }"))
    XCTAssertTrue(note.contains("self?.lookAfterFeeds?()"))
    let make = try Self.body(after: "private func makeView(for pane: SessionPane, cells: (columns: Int, rows: Int)?) -> TerminalView", in: code)
    XCTAssertTrue(make.contains("coordinator.lookAfterFeeds = { [weak self] in self?.lookAtLeadRegion(of: pane.id) }"))
    let look = try Self.body(after: "private func lookAtLeadRegion(of id: UUID)", in: code)
    XCTAssertTrue(look.contains("guard let entry = entries[id], inputObserver?.keepsLeadRegion(of: id) == true else { return }"))
    XCTAssertTrue(look.contains("guard entry.view.getTerminal().isCurrentBufferAlternate else {"))
    let service = try Self.code("Sources/Orchestration/Signals/AgentSignalsService.swift")
    let keeps = try Self.body(after: "func keepsLeadRegion(of id: UUID) -> Bool", in: service)
    XCTAssertEqual(
      keeps.trimmingCharacters(in: .whitespacesAndNewlines),
      "monitors.monitor(of: id)?.configuration.subscription.provider == .claude", "a watched Claude pane only (review-cl5b L3)")
    XCTAssertTrue(look.contains("_ = entry.coordinator.withLeadRegion(on: Self.offTheAlternateScreen)"))
    XCTAssertTrue(look.contains("_ = screen(of: id)"))
    XCTAssertTrue(code.contains("rows: [], cursorRow: 0, cursorColumn: 0, isCursorVisible: true, isAlternateScreen: false)"))
  }

  /// ⟲ Every write the view lets through is read for the lead region (an allow-list, `LeadRegionInput`), and so is
  /// every write of CommandOS's injector, before it goes in.
  func testEveryWriteIsReadForTheLeadRegion() throws {
    let code = try Self.code(Self.store)
    let admits = try Self.body(after: "private func admitted(_ bytes: Data) -> PaneInputKind?", in: code)
    let routed = try XCTUnwrap(admits.range(of: "guard case .forward(let kind) = input.route(bytes) else { return nil }")).lowerBound
    let read = try XCTUnwrap(
      admits.range(of: "if let scroll = LeadRegionInput.scroll(bytes, kind: kind) { MainActor.assumeIsolated { noteInput(scroll, at: Date()) } }"))
      .lowerBound
    XCTAssertLessThan(routed, read, "only a write that reaches the PTY")
    let automation = try Self.body(after: "nonisolated static func noteAutomationWrite(", in: code)
    XCTAssertTrue(automation.contains("guard let scroll = LeadRegionInput.scroll(ofAutomationWrite: bytes) else { return }"))
    XCTAssertTrue(automation.contains("shared.entries[id]?.coordinator.noteInput(scroll, at: time)"))
    let injector = try Self.code("Sources/Orchestration/Signals/PaneInjector.swift")
    let write = try Self.body(after: "func write(_ bytes: Data, within seconds: TimeInterval) throws", in: injector)
    let noted = try XCTUnwrap(write.range(of: "TerminalViewStore.noteAutomationWrite(bytes, pane: pane.id, at: Date())")).lowerBound
    let written = try XCTUnwrap(write.range(of: "try pane.write(bytes, within: seconds)")).lowerBound
    XCTAssertLessThan(noted, written, "noted before it goes in")
  }

  /// ⟲ The service's verdict — Deliver Now, the message seams, the rotation's observation — reads the lead region from
  /// the pane's own screen with the pane's own signals (its version) and passes it in the verdict's context; the
  /// injector's drain reads the same screen (`MonitorInjectionPane`, tested in AgentSignalsCore).
  func testTheServiceVerdictReadsTheLeadRegion() throws {
    let service = try Self.code("Sources/Orchestration/Signals/AgentSignalsService.swift")
    let verdict = try Self.body(after: "func verdict(pane: UUID, kind: WriteKind", in: service)
    XCTAssertTrue(
      verdict.contains(
        "let leadRegion = current.signals.provider == .claude ? ClaudeLeadRegion.reading(on: screen(of: pane), of: current.signals) : nil"))
    XCTAssertTrue(verdict.contains("leadRegion: leadRegion,"))
    let read = try XCTUnwrap(verdict.range(of: "let leadRegion =")).lowerBound
    let context = try XCTUnwrap(verdict.range(of: "let context = VerdictContext(")).lowerBound
    XCTAssertLessThan(read, context)
  }
}
