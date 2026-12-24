@testable import AgentSignalsCore
import AgentStateCore
import Foundation
import SessionAllocation
import SessionRotation
import XCTest
@testable import OrchestrationCore

/// The review's M1 and M2: the one click on "Corc can't tell" must reach the verdict at the write. Both protocols' defaults pass nothing, so a broken link holds in silence and no
/// test of one end sees it. The real chain: `PaneRotationControl` → its seam → `PaneAutomationHolds` → `AgentPaneMonitor` → `MonitorInjectionPane` → the verdict. Only the App's two
/// forwards are left out of it, and `RotationWiringSourceTests` pins those.
final class CodexDoubtPassChainTests: XCTestCase {
  private var folder: URL!
  private let agent = AgentRef(agentID: AgentID(), generation: .first)

  override func setUpWithError() throws {
    folder = URL(fileURLWithPath: "/private/tmp/commandos-cx8pass-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  override func tearDown() { try? FileManager.default.removeItem(at: folder) }

  private struct Silent: PaneOutputSource {
    func output(after cursor: UInt64?) -> PaneOutput { PaneOutput(frames: [], missedFrames: false) }
    var exitedAt: Date? { nil }
  }

  private struct NoWriter: PaneByteWriter {
    func write(_ bytes: Data, within seconds: TimeInterval) throws {}
  }

  /// A rollout that names a sub-agent whose own file doesn't exist: Corc can't tell of it.
  private func monitorWithADoubt(holds: PaneAutomationHolds, clock: @escaping @Sendable () -> Date = Date.init) async throws -> AgentPaneMonitor {
    let rollout = folder.appendingPathComponent("rollout.jsonl")
    let item = #"{"timestamp":"2027-01-15T08:00:10.000Z","type":"event_msg","payload":{"type":"item_completed","item":{"type":"SubAgentActivity","id":"call_1","kind":"started","agent_thread_id":"00000000-0000-4000-8000-00000000c8a4"}}}"#
    try Data((item + "\n").utf8).write(to: rollout)
    let spool = folder.appendingPathComponent("signals.jsonl").path
    try Data().write(to: URL(fileURLWithPath: spool))
    let configuration = AgentPaneSignals.Configuration(
      agent: "agent-cx8", generation: 1, subscription: .codexPersonal, spoolPath: spool, launchedAt: .distantPast,
      launchVersion: "0.164.0", expectsStatusLine: false)
    let monitor = AgentPaneMonitor(
      paneID: UUID(), configuration: configuration, source: Silent(),
      spool: SharedSpool(path: spool, rolledPath: folder.appendingPathComponent("signals.1.jsonl").path, capBytes: 8 * 1024 * 1024),
      holds: holds, clock: clock)
    monitor.followCLIFile(rollout.path)
    let deadline = Date().addingTimeInterval(10)
    while monitor.current.signals.codexThread.subAgentLiveness != .cantTell, Date() < deadline {
      _ = monitor.poll()
      try await Task.sleep(nanoseconds: 20_000_000)
    }
    XCTAssertEqual(monitor.current.signals.codexThread.subAgentLiveness, .cantTell)
    return monitor
  }

  private func holds(of pane: MonitorInjectionPane, kind: WriteKind = .handoffRequest) async -> [InjectionHold] {
    let state = await pane.drain()
    return state.signals.machine.injectionVerdict(for: kind, now: state.now, context: state.context).holds
  }

  /// ⟲ Mutants: `MonitorInjectionPane` not passing the pass on, and `PaneRotationControl` not calling its seam. The hold stands; the control's pass lifts that one hold at the write
  /// itself; the rotation hold's end, through the same control, brings it back.
  func testTheOneClickReachesTheVerdictAtTheWrite() async throws {
    let automationHolds = PaneAutomationHolds()
    let monitor = try await monitorWithADoubt(holds: automationHolds)
    let pane = MonitorInjectionPane(
      monitor: monitor, writer: NoWriter(), support: { SignalSupport(isCodexWriteEnabled: true) }, arbiter: { .granted })
    let control = PaneRotationControl(seams: DoubtSeams(pane: monitor.paneID, holds: automationHolds))

    let before = await holds(of: pane)
    XCTAssertTrue(before.contains(.codexSubAgentUnclear), "\(before)")

    await control.hold(agent)
    await control.passSubAgentDoubt(agent)
    let passed = await holds(of: pane)
    XCTAssertFalse(passed.contains(.codexSubAgentUnclear), "\(passed)")

    await control.release(agent)
    let after = await holds(of: pane)
    XCTAssertTrue(after.contains(.codexSubAgentUnclear), "\(after)")
  }

  /// ⟲ Chase, 2026-11-05: the same chain with no click. A monitor on an injected clock, its record read: the hold stands; 30 quiet minutes on, the verdict at the write passes it, with its rotation reading and its
  /// recipient saying so; a key brings it back. What the App passes on is pinned in `RotationWiringSourceTests`.
  func testThirtyQuietMinutesReachTheVerdictAtTheWrite() async throws {
    let clock = TestClock(Date(timeIntervalSince1970: 1_900_000_000))
    let monitor = try await monitorWithADoubt(holds: PaneAutomationHolds(), clock: { clock.now })
    let pane = MonitorInjectionPane(
      monitor: monitor, writer: NoWriter(), support: { SignalSupport(isCodexWriteEnabled: true) }, arbiter: { .granted })
    for kind in [WriteKind.message, .handoffRequest, .continuePrompt] {
      let held = await holds(of: pane, kind: kind)
      XCTAssertTrue(held.contains(.codexSubAgentUnclear), "\(kind): \(held)")
    }
    XCTAssertFalse(monitor.isCodexSubAgentDoubtLetGo)
    clock.advance(CodexSubAgentDoubt.quietSeconds)
    XCTAssertTrue(monitor.isCodexSubAgentDoubtLetGo)
    for kind in [WriteKind.message, .handoffRequest, .continuePrompt] {
      let passed = await holds(of: pane, kind: kind)
      XCTAssertFalse(passed.contains(.codexSubAgentUnclear), "\(kind): \(passed)")
    }
    monitor.recordUserInput(isSubmitKey: false)
    let back = await holds(of: pane, kind: .message)
    XCTAssertTrue(back.contains(.codexSubAgentUnclear), "\(back)")
  }

  /// A clock the test moves.
  private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date
    init(_ start: Date) { current = start }
    var now: Date { lock.withLock { current } }
    func advance(_ seconds: TimeInterval) { lock.withLock { current = current.addingTimeInterval(seconds) } }
  }

  /// ⟲ Mutants: `MonitorInjectionPane` not passing the wait on, `PaneRotationControl` not calling its seam, `current` not reading it (the App's badge verdict does). The wait
  /// after Plan mode gets from the control to the write, and its end takes it back. This session holds on a sub-agent doubt too: this test reads only the wait's own hold.
  func testThePlanWaitReachesTheVerdictAtTheWrite() async throws {
    let automationHolds = PaneAutomationHolds()
    let monitor = try await monitorWithADoubt(holds: automationHolds)
    let pane = MonitorInjectionPane(
      monitor: monitor, writer: NoWriter(), support: { SignalSupport(isCodexWriteEnabled: true) }, arbiter: { .granted })
    let control = PaneRotationControl(seams: DoubtSeams(pane: monitor.paneID, holds: automationHolds))

    let before = await holds(of: pane, kind: .message)
    XCTAssertFalse(before.contains(.planModeNotCarried), "\(before)")

    await control.setPlanModeWait(true, of: agent)
    let waiting = await holds(of: pane, kind: .message)
    XCTAssertTrue(waiting.contains(.planModeNotCarried), "\(waiting)")
    XCTAssertTrue(monitor.current.isPlanModeWait)
    let clicked = await holds(of: pane, kind: .deliverNow)
    XCTAssertFalse(clicked.contains(.planModeNotCarried), "\(clicked)")

    await control.setPlanModeWait(false, of: agent)
    let ended = await holds(of: pane, kind: .message)
    XCTAssertFalse(ended.contains(.planModeNotCarried), "\(ended)")
    XCTAssertFalse(monitor.current.isPlanModeWait)
  }
}

/// The real holds behind `RotationPaneSeams`; nothing else of it is asked.
private struct DoubtSeams: RotationPaneSeams {
  let pane: UUID
  let holds: PaneAutomationHolds

  func pane(of agent: AgentRef) async -> UUID? { pane }
  func setRotationHold(_ isHeld: Bool, pane: UUID) async { holds.setRotationHold(isHeld, pane: pane) }
  func passSubAgentDoubt(pane: UUID) async { holds.passSubAgentDoubt(pane: pane) }
  func setPlanModeWait(_ isWaiting: Bool, pane: UUID) async { holds.setPlanModeWait(isWaiting, pane: pane) }
  func inject(
    _ write: AutomationWrite, into pane: UUID, lease: AutomationLease, writeAhead: any AutomationWriteAhead
  ) async -> AutomationWriteOutcome { .notWritten("unused") }
  func setInputLock(_ isLocked: Bool, pane: UUID) async {}
  func unsentInput(pane: UUID) async -> UnsentInput? { nil }
  func backgroundProcesses(pane: UUID) async -> [ProtectedOperation] { [] }
  func helpersInFlight(pane: UUID) async -> [ProtectedOperation] { [] }
  func stopPhaseProcesses(pane: UUID) async -> [ProtectedOperation] { [] }
  func dependents(pane: UUID) async -> SessionDependents { .none }
  func turnSettle(pane: UUID, since handoff: HandoffMark) async -> TurnSettle { .settled }
  func noteRotationTurn(_ isStarting: Bool, pane: UUID) async {}
  func retire(_ agent: AgentRef) async -> Bool { true }
  func end(process: AgentProcessIdentity) async -> Bool { true }
}
