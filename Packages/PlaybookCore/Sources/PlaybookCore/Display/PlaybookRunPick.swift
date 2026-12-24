import Foundation

/// Which run the detail pane shows (plan §3.11). Once a run is shown it stays shown: a newer run
/// arrives at the top of the history (with its unread dot) and replaces the report being read only
/// when it is clicked. A shown run that is gone falls back to the newest.
public enum PlaybookRunPick {
  /// `ids` newest first; `pinned` is the run shown or clicked last.
  public static func shown<ID: Equatable>(in ids: [ID], pinned: ID?) -> ID? {
    if let pinned, ids.contains(pinned) { return pinned }
    return ids.first
  }
}
