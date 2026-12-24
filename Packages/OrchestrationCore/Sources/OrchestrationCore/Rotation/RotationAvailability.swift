import Foundation
import SessionRotation

/// Whether a rotation action can run for one pane now, and why not (core-three F3, §4 pane menu).
/// Pure: the App reads the facts and shows the answer in the pane menu and on the banner buttons.
public enum RotationAvailability {
  public enum Action: Sendable, Equatable {
    /// Rotate Now, and Start Fresh Session on a full context.
    case rotateNow
    /// Rotate To… another account or model.
    case rotateTo
    case showHandoff
  }

  public struct Facts: Sendable, Equatable {
    /// The pane's generation is the agent's active one. After a cutover the predecessor stays tracked
    /// until its close (review-f1); nil while the lineage is not loaded.
    public let isActiveGeneration: Bool?
    /// I1c's `canLaunchSuccessor`: the views' replay seam is wired (review-i1c N-D).
    public let canLaunchSuccessor: Bool
    /// The agent's coordinator, when it has one.
    public let status: RotationStatus?
    public let hasExited: Bool
    public let hasHandoff: Bool

    public init(
      isActiveGeneration: Bool?, canLaunchSuccessor: Bool, status: RotationStatus?, hasExited: Bool, hasHandoff: Bool
    ) {
      self.isActiveGeneration = isActiveGeneration
      self.canLaunchSuccessor = canLaunchSuccessor
      self.status = status
      self.hasExited = hasExited
      self.hasHandoff = hasHandoff
    }
  }

  public static let replaced = "A fresh session took over from this one."
  public static let noReplaySeam = "This build of Corc can't show a fresh session in the cell safely yet."
  public static let notLoaded = "Corc is still reading this agent's history."
  public static let running = "A rotation is already running."
  public static let ended = "This session has ended."
  public static let noHandoff = "This agent has no handoff yet."

  /// Whether a rotation of a pane could reach its successor at all: the launcher can show a fresh session (I28), and the
  /// agent takes writes, by its launch and by its pane's live gate (a changed contract: review-anyver F1). That is the
  /// whole rule, for either provider: a Codex pane takes writes only with Type into Codex sessions on, at its launch and
  /// now (A1, CX8), so a pane launched with it off, or a pane it went off in, is never observed and never rotates.
  public static func canFollowThrough(canLaunchSuccessor: Bool, use: AgentAutomationUse) -> Bool {
    canLaunchSuccessor && use.reason == nil
  }

  /// nil when the action can run. Rotate Now, Start Fresh Session and Rotate To end the session: never on a pane Corc may
  /// not write to, in `use`'s own words. Show Handoff writes nothing.
  public static func refusal(_ action: Action, use: AgentAutomationUse, facts: Facts) -> String? {
    if action != .showHandoff, let reason = use.reason { return reason }
    return refusal(action, facts: facts)
  }

  /// nil when the action can run, as far as the rotation's own facts say.
  public static func refusal(_ action: Action, facts: Facts) -> String? {
    if action == .showHandoff { return facts.hasHandoff ? nil : noHandoff }
    switch facts.isActiveGeneration {
    case false?: return replaced
    case nil: return notLoaded
    case true?: break
    }
    if !facts.canLaunchSuccessor { return noReplaySeam }
    if let off = facts.status?.automationOff { return off }
    if facts.status?.phase.isRunning == true { return running }
    if facts.hasExited { return ended }
    return nil
  }
}
