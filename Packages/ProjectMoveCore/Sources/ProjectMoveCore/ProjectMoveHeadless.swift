/// MV2's headless mode, `<app> --corc-move-project <old> <new> --save-plan <file> | --go <file>`: the words
/// `Scripts/rename-code-folder.sh` reads (README, "MV2's contract"). The script holds the same lines;
/// `ScriptParityTests` keeps the two the same.
public enum ProjectMoveHeadless {
  /// The mode's flag. The executable holds it as a literal: the script looks for it before it starts the app.
  public static let flag = "--corc-move-project"
  /// The mode's first output line, on stdout, before anything else.
  public static let firstLine = "corc-move-project: format 2"
  /// The line `--go` prints, on a line of its own, when the saved plan had nothing to change
  /// (`ProjectMoveOutcome.nothingToChange`; it writes no record then, so the script goes on only with this line),
  /// and when the plan already ran to the end (`alreadyDone`; its done record is there too).
  public static let nothingToChangeLine = "corc-move-project: nothing to change"
}
