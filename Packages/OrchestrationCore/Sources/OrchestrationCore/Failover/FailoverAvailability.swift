import Foundation
import SessionAllocation

/// Whether Hand Off Now can run for one pane now, and why not (core-three F5, PF1). Pure: the App reads
/// the facts and shows the answer on the banner buttons. A move the owner clicks is the owner's call, so
/// `MoveBudget` never refuses it (S4 #6); only Keep working and the automatic early handoff stop at the
/// bound.
public enum FailoverAvailability {
  public struct Facts: Sendable, Equatable {
    /// Why a rotation of this pane can't run (Rotate To's own answer: the active generation, the replay
    /// seam, a Claude session before C0b, the coordinator's state); a move is a rotation to another
    /// account.
    public let rotationRefusal: String?
    /// A move of this agent is asked for or running.
    public let isMoveAsked: Bool
    /// The target the move would take now (`FailoverTargets.choose`).
    public let target: FailoverTarget?
    /// Every other account with its reason, for "no account can take this session".
    public let options: [RotateToOption]
    /// Why the target's fresh session can't start in this folder, as last checked (`FailoverLaunchChecks`): its CLI never
    /// trusted the folder, say. Known before any move, so the offer is off with it (headed-1107d F1).
    public let launchRefusal: String?

    public init(
      rotationRefusal: String?, isMoveAsked: Bool, target: FailoverTarget?, options: [RotateToOption],
      launchRefusal: String? = nil
    ) {
      self.rotationRefusal = rotationRefusal
      self.isMoveAsked = isMoveAsked
      self.target = target
      self.options = options
      self.launchRefusal = launchRefusal
    }
  }

  /// Hand Off before the first launch check of its folder answers (`FailoverLaunchChecks.offerRefusal`): off, with no
  /// say-why sentence. The tooltip's reason only.
  public static let checking = "Corc is still checking this folder."
  public static let alreadyAsked = "A handoff of this session is already waiting or running."
  /// Keep working's handoff when another move of the session is already asked (review-f5 MF1 c), as the
  /// limit banner's "The handoff didn't finish: <reason>." takes it.
  public static let alreadyAskedReason = "another handoff of this session is already waiting or running"

  /// review-handoff2 M2: whether the banner and Corc's bubble add "Hand Off to … can't run: <refusal>." (Chase 11-07). The
  /// sentence is for a Hand Off the owner can't start: never while this pane's own move or rotation is already asked or
  /// running — the owner's own hand-off is under way — nor while the first folder check is still out. Every other reason says it. The one rule both use.
  public static func saysWhy(_ refusal: String) -> Bool {
    refusal != alreadyAsked && refusal != checking && refusal != RotationAvailability.running
  }

  /// nil when Hand Off Now can run.
  public static func refusal(_ facts: Facts) -> String? {
    if let refusal = facts.rotationRefusal { return refusal }
    if facts.isMoveAsked { return alreadyAsked }
    if facts.target == nil { return FailoverTargets.whyNone(facts.options) }
    return facts.launchRefusal
  }
}
