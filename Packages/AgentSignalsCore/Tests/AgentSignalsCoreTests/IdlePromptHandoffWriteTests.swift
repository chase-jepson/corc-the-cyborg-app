import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// lane-rsafe, end to end: the rotation's handoff request through the real monitor, `MonitorInjectionPane` and
/// `PaneInjectionRunner` into an idle Claude pane — relaunched (only its resume's `SessionStart`), or with a draft
/// the owner erased — whose screen shows Claude's empty input box (lane-paste's 2.1.296 capture of the request's
/// own moments, 80x20). The look before the first byte is what every later check of the write stands on: from that
/// byte on the box holds the request, never empty again.
final class IdlePromptHandoffWriteTests: XCTestCase {
  private var folders: [TempFolder] = []

  override func tearDown() {
    folders.forEach { $0.remove() }
    folders = []
    super.tearDown()
  }

  private struct Pane {
    let terminal: FakeTerminal
    let monitor: AgentPaneMonitor
    let injection: MonitorInjectionPane
    let clock: ShiftedClock
    let monitors: AgentPaneMonitors
    let paneID: UUID

    /// The owner's key `secondsAgo` seconds ago, through the tap's own entry (`AgentSignalsService` calls it): a
    /// text edit (`x`, Backspace) or another key (an arrow).
    func key(secondsAgo: TimeInterval, isTextEdit: Bool) {
      clock.setOffset(-secondsAgo)
      monitors.recordUserInput(pane: paneID, isSubmitKey: false, isTextEdit: isTextEdit)
      clock.setOffset(0)
    }
  }

  /// Real time, set back for a moment to stamp a key in the past.
  private final class ShiftedClock: @unchecked Sendable {
    private let lock = NSLock()
    private var offset: TimeInterval = 0

    func setOffset(_ seconds: TimeInterval) { lock.withLock { offset = seconds } }
    func now() -> Date { Date().addingTimeInterval(lock.withLock { offset }) }
  }

  /// A watched Claude pane whose session started `start` (a Relaunch's resume) 30 s ago and did nothing since, its
  /// prompt drawn and quiet. Its screen shows `before` until the first write goes in, then `after` (nil: no view).
  private func idlePane(
    start: String = "resume", before: PaneScreen?, after: PaneScreen?, lines: (FakeTerminal) throws -> Void = { _ in }
  ) throws -> Pane {
    let folder = try TempFolder()
    folders.append(folder)
    try folder.write("signals.jsonl", "")
    let terminal = FakeTerminal(spoolPath: folder.path("signals.jsonl"))
    terminal.showPrompt()
    try terminal.hook("SessionStart", ["source": start], at: Date().addingTimeInterval(-30))
    try lines(terminal)
    let configuration = AgentPaneSignals.Configuration(
      agent: testAgent, generation: 1, subscription: testAccount, spoolPath: folder.path("signals.jsonl"),
      launchedAt: Date().addingTimeInterval(-60), launchVersion: "2.1.300", expectsStatusLine: false)
    let clock = ShiftedClock()
    let monitors = AgentPaneMonitors(clock: { clock.now() })
    let paneID = UUID()
    let monitor = monitors.watch(
      paneID: paneID, configuration: configuration, source: terminal, rolledSpoolPath: folder.path("signals.1.jsonl"),
      spoolCapBytes: 8 * 1024 * 1024)
    let injection = MonitorInjectionPane(
      monitor: monitor, writer: terminal, support: { SignalSupport() }, arbiter: { .granted },
      screen: { terminal.writes.isEmpty ? before : after })
    return Pane(terminal: terminal, monitor: monitor, injection: injection, clock: clock, monitors: monitors, paneID: paneID)
  }

  private static func screens() throws -> (empty: PaneScreen, request: PaneScreen) {
    (try ClaudePasteEchoFixture.screen("rotation-w80x20-req-before"), try ClaudePasteEchoFixture.screen("rotation-w80x20-req-whole"))
  }

  /// The rotation's handoff request, one line (`ClaudePasteEchoMonitorTests`' own).
  private static func request() throws -> AutomationWrite {
    let nonce = "0f1e2d3c4b5a6978"
    let text = RotationRequest.text(nonce: nonce)
    return AutomationWrite(kind: .handoffRequest, injection: PromptInjection(line: try PromptLine.request(text, marker: nonce).get()))
  }

  private func inject(_ write: AutomationWrite, _ pane: Pane) async -> AutomationWriteOutcome {
    await PaneInjectionRunner(sleep: { try await Task.sleep(for: .seconds($0)) })
      .run(write, into: pane.injection, writeAhead: QuietWriteAhead())
  }

  private let enterKey = Data([0x0D])

  /// ⟲ The relaunched pane at its empty prompt takes the handoff request: one paste, the CR, recorded — though the
  /// screen shows the request in the box by the time the CR is decided.
  func testTheHandoffRequestGoesIntoARelaunchedPaneAtItsEmptyPrompt() async throws {
    let screens = try Self.screens()
    let pane = try idlePane(before: screens.empty, after: screens.request)
    let outcome = await inject(try Self.request(), pane)
    guard case .recorded = outcome else { return XCTFail("\(outcome)") }
    XCTAssertEqual(pane.terminal.writes.count, 2)
    XCTAssertEqual(pane.terminal.writes.last, enterKey)
  }

  /// ⟲ So does a launch's own fresh start (`startup`), and the pane after the owner erased a draft: keys long
  /// before the look, the box empty.
  func testAFreshLaunchAndAnErasedDraftTakeTheHandoffRequest() async throws {
    let screens = try Self.screens()
    let launched = try idlePane(start: "startup", before: screens.empty, after: screens.request)
    guard case .recorded = await inject(try Self.request(), launched) else { return XCTFail("startup") }
    let erased = try idlePane(before: screens.empty, after: screens.request) { terminal in
      try terminal.hook("UserPromptSubmit", ["prompt_id": "p0", "prompt": "Say ok."], at: Date().addingTimeInterval(-20))
      try terminal.hook(
        "Stop", ["prompt_id": "p0", "last_assistant_message": "ok", "background_tasks": []], at: Date().addingTimeInterval(-19))
    }
    // The owner's `x` and its Backspace, 10 s and 8 s ago.
    erased.key(secondsAgo: 10, isTextEdit: true)
    erased.key(secondsAgo: 8, isTextEdit: true)
    guard case .recorded = await inject(try Self.request(), erased) else { return XCTFail("erased") }
    XCTAssertEqual(erased.terminal.writes.last, enterKey)
  }

  /// ⟲ review-rsafe MUST-1, end to end: after the erase, ← (to pick an agent in Claude's list) 5 s ago — or a key
  /// kept before the monitor existed, which is never a text edit — and the request is not typed: the box is empty,
  /// but the key may have done what no box shows.
  func testAnOtherKeyAfterTheEraseHoldsTheRequest() async throws {
    let screens = try Self.screens()
    let arrow = try idlePane(before: screens.empty, after: screens.request)
    arrow.key(secondsAgo: 10, isTextEdit: true)
    arrow.key(secondsAgo: 8, isTextEdit: true)
    arrow.key(secondsAgo: 5, isTextEdit: false)
    let arrowOutcome = await inject(try Self.request(), arrow)
    XCTAssertEqual(arrowOutcome, .notWritten(InjectionHold.userTyping.text))
    XCTAssertTrue(arrow.terminal.writes.isEmpty)
    let kept = try idlePane(before: screens.empty, after: screens.request)
    kept.monitor.recordEarlyInput([(isSubmitKey: false, at: Date().addingTimeInterval(-10))])
    let keptOutcome = await inject(try Self.request(), kept)
    XCTAssertEqual(keptOutcome, .notWritten(InjectionHold.userTyping.text))
    XCTAssertTrue(kept.terminal.writes.isEmpty)
  }

  /// ⟲ Fail closed: a box that is not empty, a pane with no view, a frame half drawn, a pane off the alternate
  /// screen — the request is not typed at all, and the hold says why.
  func testNoByteGoesInWithoutAnEmptyBox() async throws {
    let screens = try Self.screens()
    let unseen: [(String, PaneScreen?)] = [
      ("the request already in the box", screens.request),
      ("no view", nil),
      ("half drawn", screens.empty.withRows([:], isRedrawing: true)),
      ("off the alternate screen", screens.empty.withRows([:], isAlternateScreen: false)),
    ]
    for (name, screen) in unseen {
      let pane = try idlePane(before: screen, after: screen)
      let outcome = await inject(try Self.request(), pane)
      XCTAssertEqual(outcome, .notWritten(InjectionHold.firstTurnPending.text), name)
      XCTAssertTrue(pane.terminal.writes.isEmpty, name)
    }
  }

  /// ⟲ A key typed right before the write — maybe not drawn yet — stops it: the write's looks come within the
  /// key's settle second (`DraftTracker.boxSettleSeconds`; the exact edge is `IdlePromptSafePointTests`').
  func testAKeyTheLookMayNotShowStopsTheRequest() async throws {
    let screens = try Self.screens()
    let pane = try idlePane(before: screens.empty, after: screens.request)
    pane.key(secondsAgo: 0, isTextEdit: true)
    let outcome = await inject(try Self.request(), pane)
    XCTAssertEqual(outcome, .notWritten(InjectionHold.userTyping.text))
    XCTAssertTrue(pane.terminal.writes.isEmpty)
  }

  /// ⟲ A permission prompt that shows in the idle pane holds the request, empty box or not.
  func testADialogHoldsTheRequest() async throws {
    let screens = try Self.screens()
    let pane = try idlePane(before: screens.empty, after: screens.request) { terminal in
      try terminal.hook("PermissionRequest", ["tool_name": "Bash"], at: Date().addingTimeInterval(-5))
    }
    let outcome = await inject(try Self.request(), pane)
    guard case .notWritten = outcome else { return XCTFail("\(outcome)") }
    XCTAssertTrue(pane.terminal.writes.isEmpty)
  }
}
