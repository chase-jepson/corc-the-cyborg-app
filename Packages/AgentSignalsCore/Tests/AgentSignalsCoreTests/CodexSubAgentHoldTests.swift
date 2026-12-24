import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// CT-122 (Chase, 2026-10-09): CommandOS holds its writes into a Codex pane while Codex shows a
/// sub-agent's conversation, and whenever it can't tell. Codex writes are off in the app (A20), so this
/// has no live effect until `codexWritesEnabled`: these tests turn Codex writes on in the fixture.
final class CodexSubAgentHoldTests: XCTestCase {
  private var folders: [TempFolder] = []

  override func tearDown() {
    folders.forEach { $0.remove() }
    folders = []
    super.tearDown()
  }

  /// A Codex pane at its prompt after one owner turn, quiet for 2 s, Codex writes on.
  private func readyPane() async throws -> FakeCodexPane {
    let pane = try FakeCodexPane()
    await pane.start()
    try await pane.ownerTurn()
    await pane.advance(2)
    return pane
  }

  private func run(_ write: AutomationWrite, _ pane: FakeCodexPane) async -> AutomationWriteOutcome {
    await pane.runner().run(write, into: pane, writeAhead: SubAgentWriteAhead())
  }

  /// Every write kind with no rotation hold, and the handoff request under one (the one write a rotation
  /// hold lets through): only the screen can hold them.
  private var everyWrite: [(kind: WriteKind, rotationHold: Bool)] {
    WriteKind.withNoLimitStanding.map { ($0, false) } + [(.handoffRequest, true)]
  }

  private func write(_ kind: WriteKind) throws -> AutomationWrite {
    kind == .handoffRequest ? try lineWrite(kind: kind) : try messageWrite(kind: kind)
  }

  // MARK: The verdict

  /// ⟲ A sub-agent on screen holds every write kind, Deliver Now and the handoff request included, with
  /// the CT-122 words: not one byte.
  func testASubAgentOnScreenHoldsEveryWriteKind() async throws {
    for (kind, rotationHold) in everyWrite {
      let pane = try await readyPane()
      await pane.set {
        $0.screen = .subAgent(label: "`/root/cx9_sub`")
        $0.isRotationHold = rotationHold
      }
      let outcome = await run(try write(kind), pane)
      XCTAssertEqual(outcome, .notWritten(InjectionHold.codexSubAgentShown.text), "\(kind), hold \(rotationHold)")
      let writes = await pane.writes
      XCTAssertEqual(writes, [], "\(kind), hold \(rotationHold)")
    }
  }

  /// ⟲ Fails closed: a screen CommandOS can't read — none at all, the picker over the input box, a
  /// status line cut short — holds every write kind with words that say why.
  func testAScreenThatCannotTellHoldsEveryWriteKind() async throws {
    let readings: [CodexScreenReading?] = [nil, .cannotTell(.inputBoxHidden), .cannotTell(.statusLineCut)]
    for reading in readings {
      for (kind, rotationHold) in everyWrite {
        let pane = try await readyPane()
        await pane.set {
          $0.screen = reading
          $0.isRotationHold = rotationHold
        }
        let outcome = await run(try write(kind), pane)
        let hold = CodexScreenReader.hold(for: reading, lastKeyAt: nil, now: Date())
        XCTAssertEqual(outcome, .notWritten(try XCTUnwrap(hold).text), "\(String(describing: reading)), \(kind)")
        let writes = await pane.writes
        XCTAssertEqual(writes, [], "\(String(describing: reading)), \(kind)")
      }
    }
  }

  /// ⟲ The main conversation on screen lets the write through: preface, body, guarded CR, recorded.
  func testTheMainConversationOnScreenLetsTheWriteThrough() async throws {
    let pane = try await readyPane()
    let write = try messageWrite()
    let outcome = await run(write, pane)
    guard case .recorded = outcome else { return XCTFail("\(outcome)") }
    let writes = await pane.writes
    XCTAssertEqual(writes.last, Data([0x0D]))
  }

  /// ⟲ Every checkpoint reads the screen: a sub-agent's conversation that shows after the preface went in
  /// stops the write before the body and the CR, and the breaker opens.
  func testASubAgentShownAfterThePasteWithholdsTheBodyAndTheEnter() async throws {
    let pane = try await readyPane()
    await pane.set { $0.screenOnceWritten = .subAgent(label: nil) }
    let write = try messageWrite()
    let outcome = await run(write, pane)
    XCTAssertEqual(outcome, .uncertain(InjectionHold.codexSubAgentShown.text, enterSent: false))
    let writes = await pane.writes
    XCTAssertEqual(writes, [write.injection.lineWrite])
    let breakers = await pane.breakerReasons
    XCTAssertEqual(breakers, [InjectionHold.codexSubAgentShown.text])
  }

  /// ⟲ No live effect today: with Codex writes off, the banner's words stay the gate's; the screen's hold
  /// is listed after it.
  func testWithCodexWritesOffTheGateStillSpeaksFirst() async throws {
    let pane = try await readyPane()
    let gate = SignalSupport().writeGate(provider: .codex, version: "0.161.0")
    await pane.set {
      $0.gate = gate
      $0.screen = .subAgent(label: nil)
    }
    let state = await pane.drain()
    let verdict = state.signals.machine.injectionVerdict(for: .message, now: state.now, context: state.context)
    XCTAssertEqual(verdict.holds, [.writesPaused(.providerWritesOff(.codex)), .codexSubAgentShown])
    XCTAssertEqual(verdict.reason, WritePause.providerWritesOff(.codex).text)
  }

  /// ⟲ A Claude pane's verdict never reads a Codex screen: a sub-agent reading changes nothing there.
  func testAClaudePaneIgnoresTheCodexScreen() {
    let machine = AgentInputStateMachine.claudeAtPrompt()
    let context = VerdictContext(
      writeGate: .allowed, terminal: .readyForPaste(), codexScreen: .subAgent(label: "`/root/x`"))
    XCTAssertEqual(machine.injectionVerdict(for: .message, now: Clock.at(10), context: context).holds, [])
  }

  // MARK: The monitor's pane reads the screen after each drain

  private func codexMonitor() throws -> (AgentPaneMonitors, AgentPaneMonitor, FakeTerminal) {
    let folder = try TempFolder()
    folders.append(folder)
    try folder.write("signals.jsonl", "")
    let terminal = FakeTerminal(spoolPath: folder.path("signals.jsonl"))
    terminal.print("\u{1B}[?2004h› Ask Codex to do anything", at: Date().addingTimeInterval(-5))
    let configuration = AgentPaneSignals.Configuration(
      agent: testAgent, generation: 1, subscription: .codexPersonal, spoolPath: folder.path("signals.jsonl"),
      launchedAt: Date().addingTimeInterval(-60), launchVersion: "0.161.0", expectsStatusLine: false)
    let monitors = AgentPaneMonitors()
    let monitor = monitors.watch(
      paneID: UUID(), configuration: configuration, source: terminal, rolledSpoolPath: folder.path("signals.1.jsonl"),
      spoolCapBytes: 8 * 1024 * 1024)
    return (monitors, monitor, terminal)
  }

  /// ⟲ A Codex pane's drain reads its screen: the live sub-agent screen reads as a sub-agent; no screen,
  /// or a pane made with no screen reader, can't tell.
  func testACodexDrainReadsTheScreen() async throws {
    let (monitors, monitor, terminal) = try codexMonitor()
    defer { withExtendedLifetime(monitors) {} }
    let subAgent = try CodexScreenFixture.screen("subagent-idle")
    let reading = MonitorInjectionPane(
      monitor: monitor, writer: terminal, support: { SignalSupport() }, arbiter: { .granted }, screen: { subAgent })
    let drained = await reading.drain()
    XCTAssertEqual(drained.context.codexScreen, .subAgent(label: "`/root/cx9_sub`"))
    let none = MonitorInjectionPane(
      monitor: monitor, writer: terminal, support: { SignalSupport() }, arbiter: { .granted }, screen: { nil })
    let blank = await none.drain()
    XCTAssertEqual(blank.context.codexScreen, .cannotTell(.noScreen))
    let unwired = MonitorInjectionPane(monitor: monitor, writer: terminal, support: { SignalSupport() }, arbiter: { .granted })
    let unwiredDrain = await unwired.drain()
    XCTAssertEqual(unwiredDrain.context.codexScreen, .cannotTell(.noScreen))
  }
}

private struct SubAgentWriteAhead: AutomationWriteAhead {
  func typing(_ write: AutomationWrite) async throws {}
  func finished(_ write: AutomationWrite, outcome: AutomationWriteOutcome) async {}
}
