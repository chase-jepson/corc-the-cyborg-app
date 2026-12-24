import Foundation

/// How long Codex's input box has been out of sight on an idle, settled pane (A5, CX6). No self-check finding: a finding stays
/// for the generation and has no override (H2), and the owner's `/model`, `/resume` or `/subagents` list can sit open that
/// long. So it stays a live hold, and after `patienceSeconds` only its words change. It clears when the box comes back.
public struct CodexBoxWatch: Sendable, Equatable {
  public static let patienceSeconds: TimeInterval = 60

  private var hiddenSince: Date?

  public init() {}

  func noting(_ reading: CodexScreenReading, isIdleAndSettled: Bool, at time: Date) -> CodexBoxWatch {
    // A size on its way says nothing of the box, either way (CX8h).
    guard reading != .cannotTell(.sizeSettling) else { return self }
    var next = self
    next.hiddenSince = isIdleAndSettled && reading == .cannotTell(.inputBoxHidden) ? hiddenSince ?? time : nil
    return next
  }

  /// `reading`, with its words for an input box out of sight this long.
  public func reading(_ reading: CodexScreenReading, now: Date) -> CodexScreenReading {
    guard reading == .cannotTell(.inputBoxHidden), let hiddenSince,
      now.timeIntervalSince(hiddenSince) >= Self.patienceSeconds
    else { return reading }
    return .cannotTell(.inputBoxNotFound)
  }
}
