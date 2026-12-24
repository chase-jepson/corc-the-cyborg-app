import Foundation
import PlaybookRunner

/// What MV2's headless mode prints after its first line: the dry run's plan for Chase to read (the script shows
/// it under its own plan), and what a `--go` did. Plain lines, in a fixed order.
public enum ProjectMoveWords {
  public static let nothingChanged = "Nothing was changed."

  /// The dry run's list: where, what moves, what is rewritten, what is not there, what is left, and the plan's
  /// file and hash.
  public static func dryRun(_ saved: SavedProjectMovePlan, dataFolder: URL, planFile: URL) -> [String] {
    let plan = saved.plan
    let move = plan.move
    var lines = [
      "The data folder: \(dataFolder.path)",
      "The move: \(move.oldRoot) → \(move.newRoot), and \(move.oldWorktreesRoot) → \(move.newWorktreesRoot).",
    ]
    if plan.isEmpty {
      lines.append("Nothing stored is in the old folders: --go will change nothing.")
    }
    lines += section("Rename \(plan.folderMoves.count) folder(s) in the data folder:", plan.folderMoves.map {
      "\($0.relativeFrom) → \($0.relativeTo) (for \($0.projects.joined(separator: ", ")))"
    })
    lines += section(
      "Rewrite \(plan.fileChanges.count) file(s) in the data folder, each backed up beside itself first:",
      plan.fileChanges.map(fileLine))
    if plan.heldRunsIndexSHA256 != nil {
      lines.append("Delete \(PlaybookDataFolder.folderName)/\(PlaybookDataFolder.heldRunsFileName): Corc the Cyborg makes it again at its next start.")
    }
    lines += section("Change \(plan.defaults.count) of the settings of Corc the Cyborg:", plan.defaults.map(\.key))
    lines += section("Not there, so not renamed (\(plan.missingFolders.count)):", plan.missingFolders.map {
      "\($0.kind.folderName)/\($0.key) (for \($0.projects.joined(separator: ", ")))"
    })
    lines += section(
      "Not re-keyed, because they are in \(move.oldLanesRoot) (after the move they show as missing) (\(plan.leftBehind.count)):",
      plan.leftBehind.map { "\(leftBehindKind($0.kind)): \($0.project)" })
    lines += plan.notes.map { "Note: \($0)" }
    lines.append("The plan is saved in \(planFile.path) (SHA-256 \(saved.sha256)).")
    return lines
  }

  /// What one `--go` did. When nothing was left to change, the last line is `nothingToChangeLine`.
  public static func outcome(_ outcome: ProjectMoveOutcome, plan: ProjectMovePlan) -> [String] {
    switch outcome {
    case .done(let record, let residue):
      var lines = [
        "Re-keyed: \(plan.folderMoves.count) folder(s) renamed, \(plan.fileChanges.count) file(s) rewritten, "
          + "\(plan.defaults.count) setting(s) of Corc the Cyborg changed."
      ]
      lines += section("Old paths still named in history, not changed:", residue.history.map {
        "\($0.place): \($0.hits) time(s) in \($0.files) file(s)"
      })
      lines.append("Its record: \(record.path)")
      return lines
    case .nothingToChange:
      return ["Nothing stored is in the old folders.", ProjectMoveHeadless.nothingToChangeLine]
    case .alreadyDone(let record):
      return ["This plan already ran to the end (its record: \(record.path)).", ProjectMoveHeadless.nothingToChangeLine]
    }
  }

  /// What to do when settings name an old folder after the re-key: one terminal-ready line per key to run with
  /// Corc the Cyborg quit, then the step to run again (`then`). A key the mode itself rewrites (`owned`), or one
  /// whose name holds a character that is not safe to paste, gets no line to run: it is named, for corc.
  public static func settingsNamingOldFolders(
    domain: String, keys: [String], owned: Set<String>, then: String
  ) -> [String] {
    let deletable = keys.filter { !owned.contains($0) && isSafeToPaste($0) }
    var lines: [String] = []
    if !deletable.isEmpty {
      lines.append(
        "These settings of Corc the Cyborg name the old folders, and the re-key does not change them. "
          + "With Corc the Cyborg quit, run:")
      lines += deletable.map {
        "  defaults delete \(shellWord(domain, alwaysQuoted: false)) \(shellWord($0, alwaysQuoted: true))"
      }
    }
    for key in keys where !owned.contains(key) && !isSafeToPaste(key) {
      lines.append(
        "The setting \(key.debugDescription) names the old folders, but its name holds a character that is not "
          + "safe to paste; ask corc to remove it.")
    }
    for key in keys where owned.contains(key) {
      lines.append("The setting \(key) names the old folders even after the re-key changes it; ask corc to look at it.")
    }
    return lines + [then]
  }

  /// No control, format, private-use, unassigned or separator character: a terminal shows the name as it is.
  static func isSafeToPaste(_ key: String) -> Bool {
    let unsafe: [Unicode.GeneralCategory] = [
      .control, .format, .privateUse, .unassigned, .surrogate, .lineSeparator, .paragraphSeparator,
    ]
    return !key.unicodeScalars.contains { unsafe.contains($0.properties.generalCategory) }
  }

  public static let dryRunAgain = "Then run the dry run again."
  public static let goAgain = "Then run --go again."

  /// `text` as one shell word: bare when it is plain (and `alwaysQuoted` is off), in double quotes when nothing
  /// in it is special there, else in single quotes.
  static func shellWord(_ text: String, alwaysQuoted: Bool) -> String {
    let plain = !text.isEmpty && text.unicodeScalars.allSatisfy { $0.isASCII && (
      CharacterSet.alphanumerics.contains($0) || "._-/:".unicodeScalars.contains($0))
    }
    if plain, !alwaysQuoted { return text }
    if !text.contains(where: { "\"$`\\!\n".contains($0) }) { return "\"" + text + "\"" }
    return "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
  }

  private static func section(_ title: String, _ items: [String]) -> [String] {
    items.isEmpty ? [] : [title] + items.map { "  " + $0 }
  }

  private static func fileLine(_ change: ProjectMoveFileChange) -> String {
    let place = change.pathAfter.isEmpty || change.pathAfter == change.path
      ? change.path : "\(change.path), moved to \(change.pathAfter)"
    return "\(place): \(change.fields.count) stored path(s)"
  }

  private static func leftBehindKind(_ kind: ProjectMoveLeftBehind.Kind) -> String {
    switch kind {
    case .savedSession: "a saved session"
    case .recentProject: "a recent project"
    case .playbook: "a playbook"
    case .runRecord: "a playbook run"
    }
  }
}
