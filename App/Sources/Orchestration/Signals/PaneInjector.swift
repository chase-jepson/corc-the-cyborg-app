import AgentSignalsCore
import AgentStateCore
import Foundation
import OrchestrationCore
import SessionPaneCore
import SessionRotation
import TerminalCore

/// The ONLY App code that writes automation text into a pane (core-three I1b #3, §3.5; a CommandOSShell
/// pin keeps it so). F2 (messages) and F3 (the handoff request, "Continue") hand it a composed write,
/// the arbiter lease they hold (A16) and their write-ahead record (I11); it runs AgentSignalsCore's
/// `PaneInjectionRunner` against the pane's monitor (`MonitorInjectionPane`): a drain to EOF and the
/// verdict right before the first paste and again before the CR, the body only after the preface's
/// echo, the CR only through `EnterGuard` and under the tap's lock, then the 5 s record check and the
/// breaker. One write at a time per pane, on that write's own queue, each PTY write bounded (B1); the
/// user's keys never wait for it beyond the one-byte CR.
final class PaneInjector: Sendable {
  private let signals: AgentSignalsService
  private let registry: AgentAutomationRegistry?
  /// What automation may do for an agent (review-i1a MED-6): an agent with reads only, or none, gets no
  /// write here either, whatever its own signals say.
  private let automationUse: @MainActor @Sendable (AgentRef) -> AgentAutomationUse
  private let inFlight = InFlightPanes()

  init(
    signals: AgentSignalsService, registry: AgentAutomationRegistry?,
    automationUse: @escaping @MainActor @Sendable (AgentRef) -> AgentAutomationUse
  ) {
    self.signals = signals
    self.registry = registry
    self.automationUse = automationUse
  }

  /// Types `write` into `pane` for the step that holds `lease`. Writes nothing (`.notWritten`) unless
  /// the pane is watched, runs the lease holder's agent, and every check passes.
  func inject(
    _ write: AutomationWrite, into pane: UUID, lease: AutomationLease, writeAhead: some AutomationWriteAhead
  ) async -> AutomationWriteOutcome {
    guard let registry, let monitor = await signals.monitor(of: pane), let agent = await signals.agent(of: pane),
      let session = await signals.session(of: pane)
    else {
      return .notWritten("Corc isn't watching this session.")
    }
    if let refused = await automationUse(agent).reason { return .notWritten(refused) }
    guard await inFlight.begin(pane) else { return .notWritten("Corc is already typing into this session.") }
    let arbiter = await registry.arbiter(for: agent.agentID)
    let target = MonitorInjectionPane(
      monitor: monitor, writer: SessionPaneWriter(pane: session), support: { [signals] in await signals.signalSupport },
      arbiter: { await arbiter.holds(lease) ? .granted : .busy(Self.notTheHolder) }, limitContinue: write.limitContinue,
      screen: { [signals] in await signals.screen(of: pane) })
    let outcome = await Self.runner(for: pane).run(write, into: target, writeAhead: writeAhead)
    await inFlight.end(pane)
    return outcome
  }

  static let notTheHolder = "Another automation step holds this session."

  /// The one runner, sleeping on the real clock; in a Debug build with the PTY tap's flag it tells the
  /// pane's tap of each look of the paste rule.
  private static func runner(for pane: UUID) -> PaneInjectionRunner {
    let sleep: @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    #if DEBUG
    var runner = PaneInjectionRunner(sleep: sleep)
    runner.lookTap = PtyTaps.shared.tap(for: pane)
    return runner
    #else
    return PaneInjectionRunner(sleep: sleep)
    #endif
  }
}

/// A pane's PTY as the injector writes it: past the keystroke tap, never counted as the owner's input,
/// each write bounded (B1).
private struct SessionPaneWriter: PaneByteWriter {
  let pane: SessionPane

  func write(_ bytes: Data, within seconds: TimeInterval) throws {
    #if DEBUG
    PtyTaps.shared.tap(for: pane.id)?.record(PtyTapRecord.now("src").with(bytes: bytes).sourced("automation"))
    #endif
    // cl5b: the pane's lead region reads Corc's own writes as it reads the owner's, before they go in.
    TerminalViewStore.noteAutomationWrite(bytes, pane: pane.id, at: Date())
    do {
      try pane.write(bytes, within: seconds)
    } catch PTYSessionError.writeTimedOut(let written) {
      throw PaneWriteTimedOut(written: written)
    }
  }
}

/// The panes a write is going into now.
private actor InFlightPanes {
  private var panes: Set<UUID> = []

  func begin(_ pane: UUID) -> Bool {
    panes.insert(pane).inserted
  }

  func end(_ pane: UUID) {
    panes.remove(pane)
  }
}
