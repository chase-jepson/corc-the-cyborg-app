import AgentBridgeCore
import Foundation

/// The user's own Claude status line: the command Claude would run for it, and its `padding`.
public struct ClaudeStatusLine: Sendable, Equatable {
  public let command: String
  /// Kept as he set it: Corc's status line takes his padding, so his line looks the same.
  public let padding: Double?

  public init(command: String, padding: Double? = nil) {
    self.command = command
    self.padding = padding
  }
}

/// Finds the user's effective status-line command for one launch, read-only (plan §3.3 #2, A5 addendum,
/// advisory 11). Corc's `--settings` status line replaces his for the session, so the helper
/// records Claude's stdin and then runs exactly his command with it: his line keeps working (PF5).
///
/// Claude's precedence for the launch folder: the managed policy when it has a status line — the MDM
/// plists, else `managed-settings.json` with `managed-settings.d/*.json` merged over it
/// (`ClaudeManagedSettings`; remote managed settings can't be read) — else the folder's
/// `.claude/settings.local.json`, then its `.claude/settings.json`, then the account's `settings.json`
/// (its config folder, `~/.claude` for the default account). The first with a usable `statusLine` wins.
/// A file that is missing, unreadable or not JSON is skipped, as Claude skips it. Nothing is ever written.
public enum ClaudeStatusLineResolver {
  /// Claude Code's managed settings file on macOS (set by an administrator; the policy beats every other
  /// source). Its drop-ins and the MDM plists: `ClaudeManagedSettings`.
  public static let managedSettingsPath = ClaudeManagedSettings.settingsPath

  /// The settings files Claude reads for a session in `launchDirectory` on the account whose config
  /// folder is `accountConfigDirectory`, highest precedence first.
  public static func settingsFiles(launchDirectory: String, accountConfigDirectory: String) -> [String] {
    let folder = URL(fileURLWithPath: launchDirectory, isDirectory: true).appendingPathComponent(".claude")
    return [
      managedSettingsPath,
      folder.appendingPathComponent("settings.local.json").path,
      folder.appendingPathComponent("settings.json").path,
      URL(fileURLWithPath: accountConfigDirectory, isDirectory: true).appendingPathComponent("settings.json").path,
    ]
  }

  /// The effective status line, or nil when he has none. `read` returns a file's bytes, or nil when it
  /// is missing or unreadable; `list` and `user` find the managed policy's drop-ins and MDM plists.
  /// `helperPath`: Corc's own helper — a command that is itself a `commandos-agent statusline` is
  /// dropped, never chained to (I29).
  public static func resolve(
    launchDirectory: String, accountConfigDirectory: String, helperPath: String?, read: (String) -> Data?,
    list: (String) -> [String]? = ClaudeManagedSettings.listFolder, user: String? = NSUserName()
  ) -> ClaudeStatusLine? {
    var found = ClaudeManagedSettings.policy(read: read, list: list, user: user).flatMap(statusLine(in:))
    for path in settingsFiles(launchDirectory: launchDirectory, accountConfigDirectory: accountConfigDirectory).dropFirst()
    where found == nil {
      found = read(path).flatMap(statusLine(inSettings:))
    }
    guard let statusLine = found else { return nil }
    return StatusLineSelfChain.isHelperStatusLine(statusLine.command, ownExecutablePath: helperPath) ? nil : statusLine
  }

  /// What a launch knows of his status line.
  public enum Lookup: Sendable, Equatable {
    case found(ClaudeStatusLine)
    /// He has none.
    case none
    /// His settings files couldn't be read in time.
    case unknown

    /// The status line found; nil when he has none or it is unknown.
    public var statusLine: ClaudeStatusLine? {
      if case .found(let statusLine) = self { return statusLine }
      return nil
    }
  }

  /// How long a launch waits for his settings files (`lookUp`).
  public static let lookupTimeout: TimeInterval = 0.5

  /// `resolve` on a thread of its own, waited for at most `timeout` (review-i1a LOW-2): a settings file on
  /// a stale network mount never holds the launch — which may run on the main thread — any longer. The
  /// late read finishes on its own thread and is dropped. `unknown` then: the launch passes no status
  /// line of its own, so Claude runs his as always (PF5).
  public static func lookUp(
    launchDirectory: String, accountConfigDirectory: String, helperPath: String?,
    timeout: TimeInterval = lookupTimeout, read: @escaping @Sendable (String) -> Data? = readSettingsFile
  ) -> Lookup {
    let result = BoundedWork.run(timeout: timeout) {
      resolve(launchDirectory: launchDirectory, accountConfigDirectory: accountConfigDirectory, helperPath: helperPath, read: read)
    }
    switch result {
    case nil: return .unknown
    case .some(nil): return .none
    case .some(.some(let statusLine)): return .found(statusLine)
    }
  }

  /// Reads the file at `path` as Claude finds it — through a symbolic link — but only a regular file of
  /// at most `maximumSettingsBytes` (review-i1a LOW-2): the size checked is the opened file's own
  /// (`fstat`), never a link's, and no more than the cap plus one byte is ever read. nil when it is
  /// missing, unreadable, not a regular file (the open never waits on a FIFO) or too large.
  public static func readSettingsFile(_ path: String) -> Data? {
    readSettingsFile(path, maximumBytes: maximumSettingsBytes)
  }

  /// `readSettingsFile` with another cap, for a larger config file (`~/.claude.json`, which holds the
  /// user's project history too).
  public static func readSettingsFile(_ path: String, maximumBytes: Int) -> Data? {
    let descriptor = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
    guard descriptor >= 0 else { return nil }
    defer { close(descriptor) }
    var info = stat()
    guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= maximumBytes else {
      return nil
    }
    var data = Data()
    var chunk = [UInt8](repeating: 0, count: readChunkBytes)
    while data.count <= maximumBytes {
      let wanted = min(chunk.count, maximumBytes + 1 - data.count)
      let count = chunk.withUnsafeMutableBytes { read(descriptor, $0.baseAddress, wanted) }
      if count == 0 { return data }
      if count < 0 {
        if errno == EINTR { continue }
        return nil
      }
      data.append(contentsOf: chunk[..<count])
    }
    return nil
  }

  /// Larger files are not read: no settings file is anywhere near this.
  static let maximumSettingsBytes = 4 * 1024 * 1024
  private static let readChunkBytes = 64 * 1024

  /// The `statusLine` of one settings file: an object of type `command` with a non-blank command.
  static func statusLine(inSettings data: Data) -> ClaudeStatusLine? {
    ClaudeManagedSettings.jsonSettings(data).flatMap(statusLine(in:))
  }

  static func statusLine(in settings: [String: Any]) -> ClaudeStatusLine? {
    guard let entry = settings["statusLine"] as? [String: Any],
          (entry["type"] as? String ?? "command") == "command",
          let command = entry["command"] as? String,
          !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { return nil }
    let padding = (entry["padding"] as? NSNumber).flatMap { CFGetTypeID($0) == CFBooleanGetTypeID() ? nil : $0.doubleValue }
    return ClaudeStatusLine(command: command, padding: padding)
  }
}

extension ClaudeStatusLineResolver.Lookup {
  /// What a launch passes when the launch-lookup cache had no answer for its folder (review-f2 B9,
  /// corc4's ruling): the context meter and rotation run on Corc's status line, so a launch that
  /// could not wait for the read (the main thread) still installs it — with no chained command: the
  /// user's own status line is missing for that one session. A launch whose bounded read ran out of time
  /// (the settings may sit on a stale mount) passes none of ours (LOW-2).
  public static func withoutAnswer(couldWait: Bool) -> Self {
    couldWait ? .unknown : .none
  }
}
