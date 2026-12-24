import Foundation

/// One bounded sign-in check (provider parity PP5): what to run. It gets no input — stdin closes at
/// once — and it answers by its exit code and output.
public struct SignInCommand: Sendable, Equatable {
  public let executableURL: URL
  public let arguments: [String]
  public let environment: [String: String]
  /// A neutral folder (the usage probes' own) — never a project, so no repo config applies.
  public let workingDirectory: URL
  public let timeout: TimeInterval

  public init(
    executableURL: URL, arguments: [String], environment: [String: String], workingDirectory: URL,
    timeout: TimeInterval
  ) {
    self.executableURL = executableURL
    self.arguments = arguments
    self.environment = environment
    self.workingDirectory = workingDirectory
    self.timeout = timeout
  }

  /// Hard deadline. Both checks answered in about 0.1 s in PP0; a cold start after wake gets room.
  public static let defaultTimeout: TimeInterval = 10
}

/// Why an account's sign-in is not checked. Each one reads `unknown`: not checking is never "signed out".
public enum SignInSkip: Error, Sendable, Equatable {
  /// The account's config folder is not there: the CLI would create it.
  case configFolderMissing
  /// Claude has never set up this folder: checking it would set it up (PP0 — Claude writes its global
  /// config, a lock and backups).
  case folderNotSetUp
  /// Codex keeps this account's sign-in somewhere other than its file — the keyring, "auto" or memory —
  /// or Corc cannot read that setting for sure (`CodexCredentialStore`). A check could read the
  /// keyring and show a Keychain dialog (A12), so it never runs.
  case credentialsNotInFile
  /// The environment has no HOME. Claude's Keychain read of its sign-in depends on HOME, and the default
  /// account's global config lives there.
  case homeMissing
}

/// `claude auth status --json` (PP0 item 2): exit 0 with `loggedIn: true`, or exit 1 with
/// `loggedIn: false`, and `authMethod` says how it is signed in.
public enum ClaudeSignInCommand {
  public static let arguments = ["auth", "status", "--json"]
  /// Claude's global config file. A folder without it has never been used by Claude, and checking it
  /// creates the file, a lock and a backups folder there (PP0, `fresh-config-folder-writes.json`).
  static let globalConfigName = ".claude.json"

  /// - The default account (`defaultConfigDir`, Claude's own `~/.claude`) gets NO `CLAUDE_CONFIG_DIR`,
  ///   or Claude reads a different Keychain entry and looks signed out. Its global config is
  ///   `$HOME/.claude.json`.
  /// - Any other account gets `CLAUDE_CONFIG_DIR`; its global config is inside that folder.
  ///
  /// The real HOME is kept (never replaced): Claude's sign-in read depends on it.
  public static func make(
    executablePath: String, configDir: String, defaultConfigDir: String?, baseEnvironment: [String: String],
    workingDirectory: URL, timeout: TimeInterval = SignInCommand.defaultTimeout,
    directoryExists: (String) -> Bool = ProbeFileSystem.directoryExists,
    fileExists: (String) -> Bool = ProbeFileSystem.fileExists
  ) throws(SignInSkip) -> SignInCommand {
    guard directoryExists(configDir) else { throw .configFolderMissing }
    let isDefault = defaultConfigDir.map { ProbeFileSystem.isSameFolder($0, configDir) } ?? false
    let environment = ProbeEnvironment.make(
      base: baseEnvironment, accountOverrides: isDefault ? [:] : ["CLAUDE_CONFIG_DIR": configDir])
    guard let home = environment["HOME"], !home.isEmpty else { throw .homeMissing }
    let globalConfig = URL(fileURLWithPath: isDefault ? home : configDir).appendingPathComponent(globalConfigName)
    guard fileExists(globalConfig.path) else { throw .folderNotSetUp }
    return SignInCommand(
      executableURL: URL(fileURLWithPath: executablePath), arguments: arguments, environment: environment,
      workingDirectory: workingDirectory, timeout: timeout)
  }
}

/// `codex login status` (PP0 item 3). It has no JSON option and answers on stderr: exit 0 signed in,
/// exit 1 signed out or an error.
public enum CodexSignInCommand {
  /// The check runs only for a store read as the file, and it also tells Codex so: `-c` is the
  /// session-flags layer, which beats both the account's `config.toml` and a trusted project's
  /// `.codex/config.toml` (review-codexux probes 14/15; a scratch home set to "ephemeral" read its
  /// sign-in file with it, 2026-10-02). So a keyring setting `CodexCredentialStore` cannot see — an
  /// escaped key name, a project layer — never makes the check read the keyring (A12: no Keychain
  /// dialog). The accepted cost: in those rare cases, an account with no sign-in file reads "signed
  /// out" even though Codex itself would read its keyring sign-in.
  public static let arguments = ["login", "status", "-c", #"cli_auth_credentials_store="file""#]

  /// The home is always set (`CODEX_HOME`), as for the usage probe. R16: it is checked only when Codex
  /// keeps its sign-in in the file (`credentialStore`, read each time). With the file store, a home
  /// without the file — after `codex logout`, or never signed in — is checked too, and Codex answers
  /// "Not logged in". Its only write there is the `tmp/arg0` folder every Codex start rotates (PP0).
  public static func make(
    executablePath: String, codexHome: String, baseEnvironment: [String: String], workingDirectory: URL,
    timeout: TimeInterval = SignInCommand.defaultTimeout,
    directoryExists: (String) -> Bool = ProbeFileSystem.directoryExists,
    credentialStore: (String) -> CodexCredentialStore = { CodexCredentialStore.read(codexHome: $0) }
  ) throws(SignInSkip) -> SignInCommand {
    guard directoryExists(codexHome) else { throw .configFolderMissing }
    guard credentialStore(codexHome) == .file else { throw .credentialsNotInFile }
    return SignInCommand(
      executableURL: URL(fileURLWithPath: executablePath), arguments: arguments,
      environment: ProbeEnvironment.make(base: baseEnvironment, accountOverrides: ["CODEX_HOME": codexHome]),
      workingDirectory: workingDirectory, timeout: timeout)
  }
}

extension ProbeFileSystem {
  /// Something that is not a folder is at `path` (a symlink is followed). Never opens it.
  public static func fileExists(_ path: String) -> Bool {
    var isDirectory: ObjCBool = false
    return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && !isDirectory.boolValue
  }
}
