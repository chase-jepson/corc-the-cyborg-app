#if DEBUG
import AgentSignalsCore
import AgentStateCore
import CommandOSShell
import Foundation
import SessionPaneCore
import TerminalCore

/// Debug builds only: each agent pane's PTY tap (`PtyTap`, lane-prec), when the app was launched with
/// `--commandos-debug-pty-tap`. Without the flag nothing is made and nothing is written. A tap starts when
/// the pane's view attaches — before its first frame, so a replay has the view's whole history — keeps its
/// records in memory until the pane's agent is known, then writes
/// `<data folder>/debug/pty-tap/<agent>-<generation>.tap`. The raw tap holds the message text.
final class PtyTaps: @unchecked Sendable {
  static let shared = PtyTaps(isOn: PtyTap.isOn(ProcessInfo.processInfo.arguments))

  let isOn: Bool
  private let lock = NSLock()
  private var taps: [UUID: PtyTap] = [:]
  /// Each pane's agent, once known: a tap that starts later opens its file at once.
  private var agents: [UUID: AgentRef] = [:]

  init(isOn: Bool) {
    self.isOn = isOn
  }

  /// The tap of `pane`, if one was started.
  func tap(for pane: UUID) -> PtyTap? {
    lock.withLock { taps[pane] }
  }

  /// Starts `pane`'s tap (an agent pane, the flag on), with its view's size: from now on every byte any
  /// writer puts into its PTY is recorded. Nil when there is none to start.
  func start(_ pane: SessionPane, columns: Int, rows: Int) -> PtyTap? {
    guard isOn, pane.metadata.kind == .agent else { return nil }
    let tap = lock.withLock {
      if let tap = taps[pane.id] { return tap }
      let tap = PtyTap()
      taps[pane.id] = tap
      return tap
    }
    var meta = PtyTapRecord.now("meta")
    meta.pane = pane.id.uuidString
    meta.cols = columns
    meta.rows = rows
    tap.record(meta)
    pane.session.setWriteObserver { [tap] bytes, path in
      var record = PtyTapRecord.now("in").with(bytes: bytes)
      record.path = path.rawValue
      tap.record(record)
    }
    if let agent = lock.withLock({ agents[pane.id] }) { open(tap, agent: agent) }
    return tap
  }

  /// `pane` runs `agent`: its tap gets its file under the data folder.
  func name(_ pane: UUID, agent: AgentRef) {
    guard isOn else { return }
    let tap = lock.withLock {
      agents[pane] = agent
      return taps[pane]
    }
    if let tap { open(tap, agent: agent) }
  }

  private func open(_ tap: PtyTap, agent: AgentRef) {
    var name = PtyTapRecord.now("name")
    name.agent = agent.agentID.description
    name.generation = agent.generation.description
    tap.record(name)
    let file = PtyTap.folder(in: CommandOSDataFolder.url)
      .appendingPathComponent(PtyTap.fileName(agent: agent.agentID.description, generation: agent.generation.description))
    tap.openLater(at: file)
  }

  /// `pane`'s view is gone: its tap stops.
  func end(_ pane: SessionPane) {
    guard let tap = lock.withLock({ () -> PtyTap? in
      agents[pane.id] = nil
      return taps.removeValue(forKey: pane.id)
    }) else { return }
    pane.session.setWriteObserver(nil)
    tap.closeLater()
  }
}
#endif
