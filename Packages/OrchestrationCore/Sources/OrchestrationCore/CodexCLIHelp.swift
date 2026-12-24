import Foundation

/// What `codex --help` says about the CLI installed right now. Codex updates itself, so the app asks
/// the binary instead of assuming a version.
public enum CodexCLIHelp {
  /// Runs the TUI without the shared background server (codex-cli 0.157+). Without it, 0.157.1 runs
  /// the conversation inside that server: its rollout file is written by the server, not by the pane's
  /// own process, and Corc then has no evidence of which conversation is the pane's.
  public static let noDaemonFlag = "--no-daemon"

  /// True when the help lists `--no-daemon` as an option: a line that starts with the flag, then ends
  /// or continues with whitespace. A mention inside another option's description does not count.
  public static func offersNoDaemon(helpText: String) -> Bool {
    helpText.split(whereSeparator: \.isNewline).contains { line in
      let trimmed = line.drop { $0 == " " || $0 == "\t" }
      guard trimmed.hasPrefix(noDaemonFlag) else { return false }
      let rest = trimmed.dropFirst(noDaemonFlag.count)
      return rest.first.map { $0 == " " || $0 == "\t" } ?? true
    }
  }
}
