import Foundation

/// Every watched agent pane's monitor, the spools they share, their holds, and the input typed before
/// a pane's monitor existed (core-three I1b #1, review-i1b B2, B3, B5, M5). The signals service keeps
/// one and drives it; the logic lives here so it is tested.
public final class AgentPaneMonitors: @unchecked Sendable {
  /// Keys typed into a pane with no monitor are kept this long (a pane is watched within a second of
  /// its launch), at most `earlyInputLimit` of them.
  public static let earlyInputSeconds: TimeInterval = 5
  public static let earlyInputLimit = 64

  /// Every pane's rotation hold and input lock (B2, B10).
  public let holds = PaneAutomationHolds()
  private let lock = NSLock()
  private var monitors: [UUID: AgentPaneMonitor] = [:]
  private var spools: [String: SharedSpool] = [:]
  private var earlyInputs: [UUID: [(isSubmitKey: Bool, at: Date)]] = [:]
  private let clock: @Sendable () -> Date

  public init(clock: @escaping @Sendable () -> Date = Date.init) {
    self.clock = clock
  }

  // MARK: Panes

  /// Watches pane `paneID` as the generation `configuration` names, reading `source`. The agent's spool
  /// is shared with any other monitor of that agent (B3). Input typed into the pane before now is
  /// applied first, with its own stamps (B5). A pane already watched as the same generation keeps its
  /// monitor.
  @discardableResult
  public func watch(
    paneID: UUID, configuration: AgentPaneSignals.Configuration, source: any PaneOutputSource, rolledSpoolPath: String,
    spoolCapBytes: UInt64
  ) -> AgentPaneMonitor {
    lock.withLock {
      if let existing = monitors[paneID], existing.configuration == configuration { return existing }
      let spool = spools[configuration.spoolPath]
        ?? SharedSpool(path: configuration.spoolPath, rolledPath: rolledSpoolPath, capBytes: spoolCapBytes)
      spools[configuration.spoolPath] = spool
      let monitor = AgentPaneMonitor(
        paneID: paneID, configuration: configuration, source: source, spool: spool, holds: holds, clock: clock)
      let now = clock()
      monitor.recordEarlyInput((earlyInputs.removeValue(forKey: paneID) ?? []).filter { isFresh($0.at, now: now) })
      monitors[paneID] = monitor
      return monitor
    }
  }

  public func unwatch(_ paneID: UUID) {
    lock.withLock {
      guard let monitor = monitors.removeValue(forKey: paneID) else { return }
      let path = monitor.configuration.spoolPath
      if !monitors.values.contains(where: { $0.configuration.spoolPath == path }) { spools[path] = nil }
    }
  }

  public func monitor(of paneID: UUID) -> AgentPaneMonitor? {
    lock.withLock { monitors[paneID] }
  }

  public var all: [AgentPaneMonitor] {
    lock.withLock { Array(monitors.values) }
  }

  public var watchedPanes: Set<UUID> {
    lock.withLock { Set(monitors.keys) }
  }

  // MARK: The keystroke tap

  /// The user's own key, paste or drop (`isSubmitKey` false) or Enter in pane `paneID`, before it
  /// reaches the PTY: into the pane's monitor, or kept for the monitor its launch makes in a moment
  /// (B5). Returns the monitor and what its Enter drain found; nil when the input was kept. `isTextEdit`: it
  /// only typed or erased text (lane-rsafe); kept input is never one — the monitor reads it as other keys.
  /// `isSendNow`: Claude's send-now chord (lane-sendnow); kept, it is another key too (fail closed). `isChordPrefix`:
  /// Ctrl-X, no typed key to the owner's proof (review-sendnow MUST-2); kept, it is one, as every kept key is. `codexLook`: a Codex
  /// pane's screen as the key went in (CX3); a kept key has none, so it is draft input.
  @discardableResult
  public func recordUserInput(
    pane paneID: UUID, isSubmitKey: Bool, isSendNow: Bool = false, isChordPrefix: Bool = false, isTextEdit: Bool = false,
    codexLook: CodexOverlayLook? = nil
  ) -> (monitor: AgentPaneMonitor, events: [PaneSignalEvent])? {
    let monitor: AgentPaneMonitor? = lock.withLock {
      if let monitor = monitors[paneID] { return monitor }
      let now = clock()
      var kept = (earlyInputs[paneID] ?? []).filter { isFresh($0.at, now: now) }
      kept.append((isSubmitKey, now))
      earlyInputs[paneID] = Array(kept.suffix(Self.earlyInputLimit))
      return nil
    }
    guard let monitor else { return nil }
    let events = monitor.recordUserInput(
      isSubmitKey: isSubmitKey, isSendNow: isSendNow, isChordPrefix: isChordPrefix, isTextEdit: isTextEdit,
      codexLook: codexLook)
    return (monitor, events)
  }

  /// Drops kept input that no monitor took in time (a shell pane's keys).
  public func dropStaleEarlyInput() {
    lock.withLock {
      let now = clock()
      earlyInputs = earlyInputs.compactMapValues { inputs in
        let fresh = inputs.filter { isFresh($0.at, now: now) }
        return fresh.isEmpty ? nil : fresh
      }
    }
  }

  private func isFresh(_ at: Date, now: Date) -> Bool {
    now.timeIntervalSince(at) <= Self.earlyInputSeconds
  }

  // MARK: The spool roll (B3)

  /// Rolls every watched agent's spool that passed its cap, one spool at a time (`settle` waits past
  /// the hook's deadline). Each of the agent's monitors finishes the roll before its next spool read.
  public func rollSpools(settle: () -> Void) {
    let shared = lock.withLock { Array(spools.values) }
    for spool in shared { spool.rollIfNeeded(settle: settle) }
  }
}
