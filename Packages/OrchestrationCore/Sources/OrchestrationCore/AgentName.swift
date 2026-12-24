import Foundation
import SessionAllocation
import SessionPaneCore

/// What an agent is called on its header, in its "waiting on you" banners and in the Agents list. Its
/// kind — account and model, "claude·personal·opus" — and, for the second and later agent of that kind
/// in one project, a number: "claude·personal·opus 2" (QA 2026-09-30: two agents with one name could
/// not be told apart). The number is kept for the session's life, relaunches included. The model in a name is the one
/// its session showed (`AgentSessionRecord.nameModel`, K2): a rotation that carried a `/model` change keeps it.
public enum AgentName {
  public static func label(subscription: Subscription, model: String, ordinal: Int) -> String {
    let kind = "\(subscription.provider.rawValue)·\(subscription.workspace.rawValue)·\(model)"
    return ordinal > 1 ? "\(kind) \(ordinal)" : kind
  }

  /// A saved session's name; one saved before agents were numbered has no number.
  public static func label(of descriptor: AgentSessionDescriptor) -> String {
    label(
      subscription: descriptor.subscription, model: descriptor.nameModel ?? descriptor.model,
      ordinal: descriptor.nameOrdinal ?? 1)
  }

  /// The model a session's name shows once it runs `model` on the account of a session named by `previous` — a
  /// rotation that carried a `/model` change, or its saved entry rebuilt (K2, review-kickoff SHOULD-2): `previous`
  /// ("haiku") while `model` is of its family ("claude-haiku-4-5"), else `model`'s family word ("sonnet" for
  /// "claude-sonnet-5-5"). A name never claims a model the session doesn't run. Claude ids only: every Codex id is of
  /// one "family" (gpt-6-sol, gpt-6-luna), so its callers name a Codex session by its model.
  public static func nameModel(keeping previous: String, for model: String) -> String {
    guard let family = family(of: model) else { return model }
    return family == Self.family(of: previous) ? previous : family
  }

  /// A model name's family word: "haiku" for "claude-haiku-4-5" and for "haiku", "opus" for "opus[1m]". nil for one
  /// with no letters.
  static func family(of model: String) -> String? {
    let words = model.lowercased().split { !$0.isLetter }.map(String.init)
    guard let first = words.first else { return nil }
    return first == "claude" && words.count > 1 ? words[1] : first
  }

  /// The name a launch takes, its number held in `reservations` under `id` until its record is in the grid: the model
  /// its name shows (`nameModel`, a relaunch's saved one; nil: `model`) and its number — `preferred` (a relaunch's own)
  /// while no other agent of that kind in project `projectID` has it among `records()`, `excluding` the panes it
  /// replaces, else the lowest free one (K2: a relaunch keeps the name its entry saved).
  public static func reserve(
    _ id: UUID, subscription: Subscription, model: String, nameModel: String?, projectID: String, preferred: Int?,
    among records: () -> [AgentSessionRecord], excluding: Set<UUID>, in reservations: AgentNameReservations
  ) -> (nameModel: String, ordinal: Int) {
    let shown = nameModel ?? model
    let kind = AgentNameReservations.Kind(projectID: projectID, subscription: subscription, model: shown)
    let ordinal = reservations.reserve(id, kind: kind, preferred: preferred) {
      takenOrdinals(subscription: subscription, model: shown, projectID: projectID, among: records(), excluding: excluding)
    }
    return (shown, ordinal)
  }

  /// The number an agent takes: `preferred` (a relaunch's own) while no other agent of its kind in the
  /// project has it, else the lowest free one — the first agent is 1, which shows no number.
  public static func ordinal(preferred: Int?, taken: Set<Int>) -> Int {
    if let preferred, preferred >= 1, !taken.contains(preferred) { return preferred }
    return (1...).first { !taken.contains($0) } ?? 1
  }

  /// The numbers other agents of this kind in project `projectID` hold among `records` (the agents in
  /// the grids now). `model`: the model the name shows (`nameModel`). `excluding`: the pane a relaunch
  /// replaces — its number passes to the new pane.
  public static func takenOrdinals(
    subscription: Subscription, model: String, projectID: String, among records: [AgentSessionRecord],
    excluding: Set<UUID>
  ) -> Set<Int> {
    Set(
      records.filter {
        $0.project.id == projectID && $0.subscription == subscription && $0.nameModel == model
          && !excluding.contains($0.id)
      }.map(\.nameOrdinal))
  }
}
