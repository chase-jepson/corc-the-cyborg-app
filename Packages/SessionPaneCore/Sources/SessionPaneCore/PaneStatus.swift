/// What a grid cell header shows for one pane.
public enum PaneStatus: Sendable, Equatable {
  /// Printed output within the idle threshold.
  case working
  /// An agent alive but quiet for at least the idle threshold — probably waiting on you. `sinceNanos`
  /// is when it went quiet (its last output, or its launch if it never printed).
  case waiting(sinceNanos: UInt64)
  /// A shell quiet for at least the idle threshold. Neutral: a shell at its prompt is not waiting on
  /// you (Chase ruling 2026-09-27). `sinceNanos` as for `waiting`.
  case idle(sinceNanos: UInt64)
  case exited(PaneExit)
}

/// Pure classification of a pane's activity snapshot at a given moment.
public enum PaneStatusClassifier {
  /// How long a live pane must be quiet before it reads as Waiting.
  public static let defaultIdleThresholdNanos: UInt64 = 5_000_000_000

  /// Exit always wins. Otherwise quiet time counts from the last output, or from launch if there has
  /// been none; quiet for `>= idleThresholdNanos` is Waiting for an agent and Idle for a shell.
  public static func classify(
    _ snapshot: PaneActivitySnapshot, kind: SessionPaneMetadata.Kind, nowNanos: UInt64,
    idleThresholdNanos: UInt64 = defaultIdleThresholdNanos
  ) -> PaneStatus {
    if let exit = snapshot.exit { return .exited(exit) }
    let quietSince = snapshot.lastOutputAtNanos ?? snapshot.launchedAtNanos
    guard nowNanos > quietSince, nowNanos - quietSince >= idleThresholdNanos else { return .working }
    switch kind {
    case .agent: return .waiting(sinceNanos: quietSince)
    case .shell: return .idle(sinceNanos: quietSince)
    }
  }

  /// The cell header can use positive screen evidence that an agent is already waiting for input.
  /// Output recency remains the fallback, and exit still wins. This does not change the activity-based
  /// status used by notifications and project attention.
  public static func headerStatus(
    _ snapshot: PaneActivitySnapshot, kind: SessionPaneMetadata.Kind, nowNanos: UInt64,
    visiblyAwaitingInput: Bool
  ) -> PaneStatus {
    let status = classify(snapshot, kind: kind, nowNanos: nowNanos)
    guard kind == .agent, visiblyAwaitingInput, case .working = status else { return status }
    return .waiting(sinceNanos: snapshot.lastOutputAtNanos ?? snapshot.launchedAtNanos)
  }
}

extension PaneStatus {
  /// The header's status word: `Working`, `Waiting`, `Idle`, `Exited (code 3)`, `Exited (signal 9)`, `Exited`.
  public var label: String {
    switch self {
    case .working: "Working"
    case .waiting: "Waiting"
    case .idle: "Idle"
    case .exited(.code(let code)): "Exited (code \(code))"
    case .exited(.signal(let signal)): "Exited (signal \(signal))"
    case .exited(.unknown): "Exited"
    }
  }

  /// The status word for a cell too narrow for `label`: `Exited` without its code or signal. The
  /// other words are already short.
  public var shortLabel: String {
    if case .exited = self { return "Exited" }
    return label
  }
}
