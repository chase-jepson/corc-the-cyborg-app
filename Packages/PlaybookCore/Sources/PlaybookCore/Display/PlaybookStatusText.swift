import Foundation

/// The lines above the Playbooks window's detail pane, and the notes about what stops a project's
/// playbooks (plan §3.10, §3.11).
public enum PlaybookStatusText {
  /// An unreadable `state.json` (A15): the store's reason — already a sentence that says the file
  /// can't be read, and why — then what that means (QA pass 3 B6).
  public static func unreadableState(_ reason: String) -> String {
    "\(sentence(reason, orElse: "The Playbooks state file can't be read.")) Nothing runs until you move it aside."
  }

  /// A project whose `.commandos/playbooks` folder can't be read: the scan's reason, which already
  /// says what is wrong, then what that means (review-pbfix round).
  public static func unreadableFolder(_ reason: String) -> String {
    "\(sentence(reason, orElse: "The project's .commandos/playbooks folder can't be read.")) "
      + "None of this project's playbooks can run."
  }

  /// A repository Corc can't copy (bare, a submodule): the scan's reason, which says which kind
  /// it is, then why its playbooks cannot run.
  public static func unsupportedRepository(_ reason: String) -> String {
    "\(sentence(reason, orElse: "This repository is not laid out the usual way.")) Corc can't make copies of it. "
      + "A run needs its own copy, so its playbooks cannot run."
  }

  /// The detail pane's note for a run that waits behind another (one run at a time, A7).
  public static let waitingNote = "Waiting to run. It starts when the run in progress ends."

  /// The sidebar row's run line (plan §3.11): "Waiting to run" while a run waits behind another (QA
  /// pass 4 LOW-5: the row said nothing), else "Running" while the newest run has no outcome, how it
  /// ended, or "No runs yet".
  public static func rowRunLine(isQueued: Bool, hasRun: Bool, newestOutcome: PlaybookRunOutcome?) -> String {
    if isQueued { return "Waiting to run" }
    guard hasRun else { return "No runs yet" }
    return newestOutcome?.shortText ?? "Running"
  }

  /// `reason` as one sentence: trimmed, with a period when it ends without one; `fallback` when empty.
  private static func sentence(_ reason: String, orElse fallback: String) -> String {
    let text = reason.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let last = text.last else { return fallback }
    return ".!?".contains(last) ? text : text + "."
  }
}
