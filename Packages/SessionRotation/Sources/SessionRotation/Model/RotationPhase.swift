import Foundation

/// Where one agent's rotation stands (plan §3.8). Happy path:
///
///   nominal → pending → awaitingSafePoint → requestingHandoff → spinningUp → seeding → awaitingReady
///           → paused → cutover → retiring → rotated
///
/// - `requestingHandoff` holds every other automation write into the predecessor (I7) and asks it for
///   the handoff. A context-full predecessor skips it: Corc builds the handoff (fold B).
/// - `seeding` types nothing: the successor reads its kickoff as its first prompt (A7).
/// - `awaitingReady` comes before `paused`: the predecessor keeps its cell and messages until the
///   successor confirmed the handoff (I5).
/// - `paused` comes before `cutover`: the predecessor's input is locked before the active generation
///   flips (I7).
/// - `retiring` comes after a won cutover; a crash there is finished by launch recovery (I8).
///
/// Any failure before a won cutover lands in `rolledBack`: the successor ends, the hold lifts, and the
/// predecessor keeps everything.
public enum RotationPhase: String, Codable, Sendable, Equatable, CaseIterable {
  /// No trigger: the agent runs normally.
  case nominal
  /// A trigger fired and the banner shows it; nothing has started (notice, Not Now, Ask first).
  case pending
  /// Committed to rotate; waiting for a positive at-prompt verdict and no background process.
  case awaitingSafePoint
  /// The handoff request was typed; waiting for the predecessor's final reply.
  case requestingHandoff
  /// Launching the successor in a hidden pane with its kickoff as the initial prompt.
  case spinningUp
  /// The successor reads its kickoff. Nothing is typed (A7).
  case seeding
  /// Waiting for the successor's first reply to carry the readiness nonce.
  case awaitingReady
  /// The predecessor's input is locked.
  case paused
  /// The journal CAS that makes the successor the active generation.
  case cutover
  /// The successor took the cell; the predecessor ends by signal (A8).
  case retiring
  /// Done: the successor is the active generation.
  case rotated
  /// Stopped before a won cutover; the predecessor keeps everything.
  case rolledBack

  /// A run is under way: from the first step after the safe point up to the end of retirement.
  public var isRunning: Bool {
    switch self {
    case .requestingHandoff, .spinningUp, .seeding, .awaitingReady, .paused, .cutover, .retiring: true
    case .nominal, .pending, .awaitingSafePoint, .rotated, .rolledBack: false
    }
  }

  /// A limit hit here rolls the rotation back (A16): the predecessor's input is not locked yet.
  public var rollsBackOnLimitHit: Bool {
    switch self {
    case .requestingHandoff, .spinningUp, .seeding, .awaitingReady: true
    default: false
    }
  }

  /// Past the point where a failover may start (A16).
  public var isPastCutover: Bool { self == .cutover || self == .retiring }
}

/// The names this package writes as lineage `rotationPhase` events (History and recovery read them).
public enum RotationLineageNames {
  static let reasonPrefix = "reason."

  /// The run's first event: why it started, for History ("reason: Claude 5-hour limit").
  public static func reasonPhase(_ reason: RotationReason) -> String { reasonPrefix + reason.rawValue }

  /// The reason a `reasonPhase` name carries, or nil for any other phase name.
  public static func reason(fromPhase name: String) -> RotationReason? {
    guard name.hasPrefix(reasonPrefix) else { return nil }
    return RotationReason(rawValue: String(name.dropFirst(reasonPrefix.count)))
  }
}
