import Foundation

/// Codex's own update cache: `version.json` in each account's `CODEX_HOME`. In codex-cli 0.157.1 it reads
/// `{"latest_version":"0.159.2","last_checked_at":"2026-09-30T14:53:52.309085Z","dismissed_version":null}`
/// (read 2026-10-02). Codex's TUI refreshes it when it starts, at most every 20 h, and only while its
/// update check is on. Sessions that Corc starts turn that check off (R10), and other Codex runs
/// do not refresh it: scheduled `codex exec` runs on 2026-10-01 and 10-02 left it at 2026-09-30. So it
/// is only as fresh as the last Codex started outside Corc. It says a version was out then, never
/// that nothing newer is out now. `dismissed_version` is the version Chase skipped with "Skip until next
/// version" in Codex's own dialog: the note respects it (corc ruling, 2026-10-02).
public enum CodexOwnUpdateCache {
  /// What one account's file says.
  public struct Entry: Sendable, Equatable {
    /// The newest version Codex last found; nil when it holds no release number.
    public let latest: CodexVersion?
    /// The version skipped in Codex's dialog; nil when none was.
    public let dismissed: CodexVersion?

    public init(latest: CodexVersion?, dismissed: CodexVersion?) {
      self.latest = latest
      self.dismissed = dismissed
    }
  }

  static let fileName = "version.json"
  /// The real file is about 100 bytes; a larger file is not read.
  static let byteLimit = 64 * 1_024

  /// The file of the account at `codexHome`; nil when it is missing or not a JSON object.
  public static func read(codexHome: String) -> Entry? {
    let url = URL(fileURLWithPath: codexHome, isDirectory: true).appendingPathComponent(fileName)
    return JSONFile.object(at: url, byteLimit: byteLimit).map(entry(in:))
  }

  static func entry(in cache: [String: Any]) -> Entry {
    Entry(
      latest: (cache["latest_version"] as? String).flatMap(CodexVersion.init),
      dismissed: (cache["dismissed_version"] as? String).flatMap(CodexVersion.init))
  }
}
