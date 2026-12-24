import Foundation

/// How a piece of Playbooks status reads at a glance (plan §3.11). The app maps each to a color: the
/// system's in the sidebar (themes plan A14.1), the theme's in the detail pane.
public enum PlaybookTone: Equatable, Sendable {
  /// On, Running.
  case active
  /// Worth a look: Chase's own pause, Needs review, new findings.
  case attention
  /// Something is wrong: a self-pause, an invalid file, a failed run, a fence breach.
  case problem
  /// Nothing to do: Off, Missing, Codex off, Unknown (the state banner says why), a quiet run.
  case neutral
}

extension PlaybookChip {
  /// The row's chip (plan §3.11): On · Paused · Off · Needs review · Invalid · Missing · Codex off ·
  /// Unknown · Running 3:12. `elapsed` is how long the run in flight has run; nil shows plain "Running".
  public func label(elapsed: TimeInterval?) -> String {
    switch self {
    case .running: elapsed.map { "Running \(PlaybookTimeText.elapsed($0))" } ?? "Running"
    case .missing: "Missing"
    case .invalid: "Invalid"
    case .codexOff: "Codex off"
    case .needsReview: "Needs review"
    case .paused: "Paused"
    case .on: "On"
    case .off: "Off"
    case .unknown: "Unknown"
    }
  }

  public var tone: PlaybookTone {
    switch self {
    case .running, .on: .active
    case .needsReview, .paused(.byOwner): .attention
    case .invalid, .paused(.failures), .paused(.fenceBreach), .paused(.modelNotFound): .problem
    case .off, .missing, .codexOff, .unknown: .neutral
    }
  }
}
