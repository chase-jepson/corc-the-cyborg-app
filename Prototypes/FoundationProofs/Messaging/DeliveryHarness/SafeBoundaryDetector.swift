import Foundation

/// A managed-hook state signal (A1-1). Each seeded Claude proof workspace runs a decision-neutral hook
/// script that appends `(event, sessionID, timestamp)` to a drop file OUTSIDE the repo. `sessionID` is
/// correlation-only — restart-leg resume keys come from the documented resume surface, never from here.
public struct HookSignal: Sendable, Equatable {
  public enum Event: String, Sendable, Equatable {
    case sessionStart = "SessionStart"
    case stop = "Stop"
  }
  public let event: Event
  public let sessionID: String
  public let timestamp: Date

  public init(event: Event, sessionID: String, timestamp: Date) {
    self.event = event
    self.sessionID = sessionID
    self.timestamp = timestamp
  }
}

/// The recorded adapter constants (A1-2). Both appear in the evidence report.
public struct SafeBoundaryConstants: Sendable, Equatable {
  /// Time after a `Stop` before an idle boundary is declared, so injection cannot race a draining
  /// queued message (reference default 1.5 s).
  public let postStopQuietWindow: TimeInterval
  /// A hook signal older than this, relative to the newest observed session event, no longer outranks
  /// the lower layers — the ladder downgrades and records it (reference default ~30 s).
  public let hookStalenessT: TimeInterval
  /// PTY output-quiescence debounce before the fallback layer declares an idle boundary.
  public let ptyDebounce: TimeInterval

  public init(postStopQuietWindow: TimeInterval, hookStalenessT: TimeInterval, ptyDebounce: TimeInterval) {
    self.postStopQuietWindow = postStopQuietWindow
    self.hookStalenessT = hookStalenessT
    self.ptyDebounce = ptyDebounce
  }

  public static let reference = SafeBoundaryConstants(
    postStopQuietWindow: 1.5, hookStalenessT: 30, ptyDebounce: 0.75)
}

/// Which ladder layer detected a boundary (A1-2). Recorded per cell in the evidence report.
public enum BoundaryLayer: String, Sendable, Equatable {
  case hookPrimary       // layer 1: seeded managed-hook signals
  case ptyFallback       // layer 2: PTY-observable output quiescence (hooks absent or stale)
  case processBackstop   // layer 3: process-table state only — honest degraded detection
  case none              // no recipient / no boundary
}

/// The detector's verdict: which layer produced it, whether an idle safe boundary is present RIGHT NOW,
/// and an honest note. `atIdleBoundary == true` is the only state in which the prompt-boundary adapter
/// may inject.
public struct BoundaryDetection: Sendable, Equatable {
  public let layer: BoundaryLayer
  public let atIdleBoundary: Bool
  public let note: String

  public init(layer: BoundaryLayer, atIdleBoundary: Bool, note: String) {
    self.layer = layer
    self.atIdleBoundary = atIdleBoundary
    self.note = note
  }
}

/// A snapshot of everything the detector reasons over for ONE target session. `hookSignals` is the
/// UNFILTERED shared drop file (self-pair cells share one workspace + one drop file); the detector
/// filters to `sessionID`. `activeTurnStartedAt` is the harness's own knowledge that it submitted a
/// turn (the busy task) — with only `Stop`/`SessionStart` seeded, this is how an in-flight turn is
/// known before its `Stop` arrives.
public struct SafeBoundaryObservation: Sendable, Equatable {
  public let sessionID: String
  public let hookSignals: [HookSignal]
  public let activeTurnStartedAt: Date?
  public let ptyQuiescentSince: Date?
  public let processAlive: Bool
  public let newestObservedEventAt: Date?

  public init(
    sessionID: String, hookSignals: [HookSignal], activeTurnStartedAt: Date?,
    ptyQuiescentSince: Date?, processAlive: Bool, newestObservedEventAt: Date?
  ) {
    self.sessionID = sessionID
    self.hookSignals = hookSignals
    self.activeTurnStartedAt = activeTurnStartedAt
    self.ptyQuiescentSince = ptyQuiescentSince
    self.processAlive = processAlive
    self.newestObservedEventAt = newestObservedEventAt
  }
}

/// The A1-2 hooks-first safe-boundary detection ladder (pure). Attribution: this hooks-first ordering
/// adopts the design idea from Orca (MIT, Lovecast Inc.) recorded in
/// THIRD-PARTY-NOTICES.md; NO Orca code is copied — the ladder is written from
/// the documented hooks contract.
public struct SafeBoundaryDetector: Sendable {
  public let constants: SafeBoundaryConstants

  public init(constants: SafeBoundaryConstants = .reference) {
    self.constants = constants
  }

  public func detect(_ observation: SafeBoundaryObservation, now: Date) -> BoundaryDetection {
    // Interleave correctness: consider ONLY this session's hook signals, even when two sessions share
    // one workspace and one drop file. A named test pins this filter.
    let myHooks = observation.hookSignals.filter { $0.sessionID == observation.sessionID }
    let newestHook = myHooks.max { $0.timestamp < $1.timestamp }

    // Staleness gate: a hook signal outranks the lower layers only while it is FRESH relative to the
    // newest observed session event. A crashed/failed hook (events keep happening but no new hook
    // record) ages out and the ladder downgrades.
    let hooksFresh: Bool = {
      guard let newestHook else { return false }
      guard let newest = observation.newestObservedEventAt else { return true }
      // MUTATION POINT (5c-10): ignoring staleness T (or otherwise letting a stale/absent hook keep
      // outranking the lower layers) is a ladder-order violation — a stale hook must downgrade.
      return newest.timeIntervalSince(newestHook.timestamp) <= constants.hookStalenessT
    }()

    if hooksFresh, let newestHook {
      return primaryDetection(myHooks: myHooks, newestHook: newestHook, observation: observation, now: now)
    }
    return fallbackDetection(observation: observation, now: now, hooksWereStale: newestHook != nil)
  }

  // Layer 1: hook-signaled boundaries.
  private func primaryDetection(
    myHooks: [HookSignal], newestHook: HookSignal, observation: SafeBoundaryObservation, now: Date
  ) -> BoundaryDetection {
    let lastStop = myHooks.filter { $0.event == .stop }.max { $0.timestamp < $1.timestamp }
    let lastStart = myHooks.filter { $0.event == .sessionStart }.max { $0.timestamp < $1.timestamp }

    // An active turn is one the harness submitted AFTER the last observed Stop (or with no Stop yet).
    let activeTurn: Bool = {
      guard let started = observation.activeTurnStartedAt else { return false }
      if let stop = lastStop { return started > stop.timestamp }
      return true
    }()
    if activeTurn {
      return BoundaryDetection(
        layer: .hookPrimary, atIdleBoundary: false, note: "active turn in progress; holding for its Stop")
    }
    if let stop = lastStop {
      if now.timeIntervalSince(stop.timestamp) >= constants.postStopQuietWindow {
        return BoundaryDetection(
          layer: .hookPrimary, atIdleBoundary: true, note: "post-Stop quiet window elapsed")
      }
      return BoundaryDetection(
        layer: .hookPrimary, atIdleBoundary: false, note: "within post-Stop quiet window; holding")
    }
    if lastStart != nil {
      // SessionStart, no Stop, no active turn → idle-at-launch. Idle-FIRST detection at layer 1, not a
      // downgrade (A1-2).
      return BoundaryDetection(
        layer: .hookPrimary, atIdleBoundary: true, note: "idle-at-launch (SessionStart, no turn)")
    }
    return BoundaryDetection(layer: .hookPrimary, atIdleBoundary: false, note: "no boundary signal yet")
  }

  // Layer 2 / 3: PTY quiescence, then process-table backstop.
  private func fallbackDetection(
    observation: SafeBoundaryObservation, now: Date, hooksWereStale: Bool
  ) -> BoundaryDetection {
    let downgradeNote = hooksWereStale ? "hooks stale, downgraded" : "no hook signals"
    if let quiescentSince = observation.ptyQuiescentSince {
      if now.timeIntervalSince(quiescentSince) >= constants.ptyDebounce {
        return BoundaryDetection(
          layer: .ptyFallback, atIdleBoundary: true, note: "\(downgradeNote); PTY quiescence boundary")
      }
      return BoundaryDetection(
        layer: .ptyFallback, atIdleBoundary: false, note: "\(downgradeNote); PTY debounce not met")
    }
    if observation.processAlive {
      return BoundaryDetection(
        layer: .processBackstop, atIdleBoundary: false,
        note: "\(downgradeNote); process alive, no turn evidence — degraded detection")
    }
    return BoundaryDetection(layer: .none, atIdleBoundary: false, note: "no recipient process")
  }
}
