import Foundation

/// Whether Claude runs Corc's hooks for a launch, from the user's own settings, read-only (V1h
/// delta 4, V1d). `disableAllHooks: true` in the account's, the project's or the local settings turns off
/// every hook — Corc's too — and the status line, with no message: the pane gets no signals, so its
/// automation stays off (fail closed) and nothing says why. The highest of those three that sets it
/// decides (Corc's own `--settings`, above them, never does). The managed policy
/// (`ClaudeManagedSettings`) beats them all: its `disableAllHooks` turns every hook off, its
/// `allowManagedHooksOnly` every hook but its own. Corc never turns the user's hooks back on (Chase's
/// Q77, default): the pane says why instead.
public enum ClaudeHooksCheck: Sendable, Equatable {
  case on
  /// Off, with the words the pane shows.
  case off(String)
  /// The settings could not be read in time.
  case unknown

  public static let disabledNote =
    "Claude's hooks are off for this folder (disableAllHooks), so Corc automation is off in this pane."
  public static let managedOnlyNote =
    "Claude's managed settings run only their own hooks (allowManagedHooksOnly), so Corc automation is off in this pane."

  /// The pane's words; nil unless the hooks are off.
  public var note: String? {
    if case .off(let note) = self { return note }
    return nil
  }

  public static func check(
    launchDirectory: String, accountConfigDirectory: String, read: (String) -> Data?,
    list: (String) -> [String]? = ClaudeManagedSettings.listFolder, user: String? = NSUserName()
  ) -> ClaudeHooksCheck {
    if let policy = ClaudeManagedSettings.policy(read: read, list: list, user: user) {
      if ClaudeManagedSettings.boolean(policy["disableAllHooks"]) == true { return .off(disabledNote) }
      if ClaudeManagedSettings.boolean(policy["allowManagedHooksOnly"]) == true { return .off(managedOnlyNote) }
    }
    let files = ClaudeStatusLineResolver.settingsFiles(
      launchDirectory: launchDirectory, accountConfigDirectory: accountConfigDirectory
    ).dropFirst()
    for path in files {
      guard let settings = read(path).flatMap(ClaudeManagedSettings.jsonSettings),
        let disabled = ClaudeManagedSettings.boolean(settings["disableAllHooks"])
      else { continue }
      return disabled ? .off(disabledNote) : .on
    }
    return .on
  }
}
