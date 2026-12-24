import AgentStateCore
import Foundation

/// Whether automation may use its data folder (plan §3.7; review-i1a MED-1, M24) — the one place it is
/// decided. The hub routes every check through it: at launch for the recent projects, and for each
/// project opened later.
public enum AutomationDataFolder {
  /// Why automation can't use `layout`'s folder, or nil when it can:
  /// - the folder lies inside a project root, where Git or an agent could pick up its data;
  /// - the app carries no helper, which every automation launch names.
  ///
  /// Reads the disk (`realpath`, `stat`): on a stale network mount it blocks its thread, so the caller
  /// runs it on a thread of its own, never the main one.
  public static func problem(
    layout: AgentDataLayout, projectRoots: [URL], helperPath: String,
    isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
  ) -> String? {
    do {
      try layout.checkOutside(projectRoots: projectRoots)
    } catch {
      return "Automation is off: \(error)"
    }
    guard isExecutable(helperPath) else { return "Automation is off: this build has no commandos-agent helper." }
    return nil
  }
}

/// Whether new launches get automation while the data-folder checks run (review-i1a MED-1): off while
/// any check is still running — a launch then gets none, which is safe — and off for good once one
/// fails, so a later check that passes never turns it back on.
public struct AutomationStartGate: Sendable, Equatable {
  /// A running check, handed back when it finishes.
  public struct Check: Hashable, Sendable {
    let number: Int
  }

  public static let checkingReason = "Automation is starting: Corc is checking its data folder."

  private var running: Set<Check> = []
  private var made = 0
  /// The first problem found; it stays for the run.
  public private(set) var problem: String?

  /// `problem`: one known before any check (a data folder path the layout refuses).
  public init(problem: String? = nil) {
    self.problem = problem
  }

  /// Why new launches get no automation now; nil when they do.
  public var offReason: String? {
    problem ?? (running.isEmpty ? nil : Self.checkingReason)
  }

  public mutating func beginCheck() -> Check {
    made += 1
    let check = Check(number: made)
    running.insert(check)
    return check
  }

  /// `check` is done; `problem` is what it found, nil when it passed.
  public mutating func finish(_ check: Check, problem found: String?) {
    running.remove(check)
    if problem == nil { problem = found }
  }
}
