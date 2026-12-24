import CommandOSShell
import Foundation
import TerminalCore

public enum SessionLauncherError: Error, Equatable, Sendable {
  /// The configured (explicit) executable path was not usable. Fail CLOSED here, never fall back to a
  /// PATH search — a caller who configured a specific binary (e.g. a pinned Claude/Codex install) must
  /// get an honest error, not a silent substitution of whatever else PATH happens to resolve.
  case configuredExecutableUnusable(String)
  /// No configured path was given and `commandName` could not be found on PATH.
  case executableNotFoundOnPath(String)
  /// The project folder does not exist (e.g. it was deleted or renamed since the session was first
  /// launched). Checked before spawning: the child would otherwise `_exit(126)` with no visible reason.
  case projectDirectoryMissing(String)
}

/// One session launch request. `commandName` is the PATH-searchable name (e.g. "claude", "codex");
/// `configuredExecutablePath`, when set, is an explicit override that is tried FIRST and, if unusable,
/// fails closed rather than falling back to PATH (WS-B ruling, command-orc 2026-09-08: general launcher,
/// no SHA-pin, but working directory / binary path / config-home env are first-class inputs).
public struct SessionLaunchRequest: Sendable {
  public let commandName: String
  public let configuredExecutablePath: String?
  public let arguments: [String]
  public let projectDirectory: String
  /// Layered over the resolved base environment — e.g. `CLAUDE_CONFIG_DIR` / the Codex equivalent for a
  /// specific subscription (WS-E's per-subscription pinning). Never touches `HOME` implicitly; a caller
  /// that needs to override HOME does so explicitly here.
  public let environmentOverrides: [String: String]
  /// Every variable whose name starts with one of these is dropped from the child environment —
  /// after the overrides are layered, so nothing can put one back. Agents drop `GIT_`: an ambient
  /// `GIT_DIR` / `GIT_WORK_TREE` would point every git command the agent runs at another repository
  /// than the folder it was launched in (e.g. the main folder instead of its own copy).
  public let removedEnvironmentPrefixes: [String]
  /// Set last, after the removal: Corc's own variables whose names share a removed prefix — an
  /// agent drops every inherited `CLAUDE_CODE_*`, yet gets `CLAUDE_CODE_DISABLE_FEEDBACK_SURVEY=1` from
  /// Corc (core-three plan §3.6).
  public let protectedEnvironmentOverrides: [String: String]

  public init(
    commandName: String, configuredExecutablePath: String? = nil, arguments: [String] = [],
    projectDirectory: String, environmentOverrides: [String: String] = [:],
    removedEnvironmentPrefixes: [String] = [], protectedEnvironmentOverrides: [String: String] = [:]
  ) {
    self.commandName = commandName
    self.configuredExecutablePath = configuredExecutablePath
    self.arguments = arguments
    self.projectDirectory = projectDirectory
    self.environmentOverrides = environmentOverrides
    self.removedEnvironmentPrefixes = removedEnvironmentPrefixes
    self.protectedEnvironmentOverrides = protectedEnvironmentOverrides
  }
}

/// Resolves an arbitrary CLI in an arbitrary project directory and builds the `PTYSession.Configuration`
/// to launch it — the WS-B generalization of `GuardedSessionLauncher` (Task 5's proof-scoped, SHA-pinned
/// launcher) with the pin dropped and every guard-critical input made a parameter: no fixed proof home,
/// no fixed executable. `launchEnvironment` is injected (the app's real `ProcessLaunchEnvironment`
/// instance, per the integration lane's wiring contract) — this type never resolves its own environment.
public struct SessionLauncher: Sendable {
  private let launchEnvironment: ProcessLaunchEnvironment
  /// PATH search seam — overridable for tests so resolution does not depend on the host's real PATH
  /// contents. Production default walks `PATH` entries left to right, first executable match wins (the
  /// same left-to-right precedence a shell uses).
  private let pathResolver: @Sendable (_ commandName: String, _ environment: [String: String]) -> String?
  /// Executable-file-at-path check — overridable for tests (a real filesystem check cannot be made to
  /// return "yes" for a path that doesn't exist without dropping a real fixture file, so tests inject a
  /// fake instead of touching disk).
  private let isExecutableFile: @Sendable (String) -> Bool
  /// Folder-exists check — overridable for tests, like `isExecutableFile`.
  private let directoryExists: @Sendable (String) -> Bool
  /// Variables computed when each launch happens (the theme's `COLORFGBG`), under the request's own
  /// overrides. Read at every `makeConfiguration`, so a relaunch gets the current value.
  private let environmentAtLaunch: @Sendable () -> [String: String]

  public init(
    launchEnvironment: ProcessLaunchEnvironment,
    pathResolver: @escaping @Sendable (String, [String: String]) -> String? = SessionLauncher.searchPath,
    isExecutableFile: @escaping @Sendable (String) -> Bool = SessionLauncher.isExecutableProgram,
    directoryExists: @escaping @Sendable (String) -> Bool = SessionLauncher.isDirectory,
    environmentAtLaunch: @escaping @Sendable () -> [String: String] = { [:] }
  ) {
    self.launchEnvironment = launchEnvironment
    self.pathResolver = pathResolver
    self.isExecutableFile = isExecutableFile
    self.directoryExists = directoryExists
    self.environmentAtLaunch = environmentAtLaunch
  }

  public static func isDirectory(_ path: String) -> Bool {
    var isDirectory: ObjCBool = false
    return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
  }

  /// An executable file that is not a folder: a folder's search bit passes `isExecutableFile`, and
  /// running one fails with code 127. Both checks follow symlinks, so a link to a program (nvm's
  /// `claude`) counts and a link to a folder does not.
  public static func isExecutableProgram(_ path: String) -> Bool {
    FileManager.default.isExecutableFile(atPath: path) && !isDirectory(path)
  }

  /// Resolve the executable to run: the configured path if one was given (fail closed if it is not
  /// usable — see `SessionLauncherError.configuredExecutableUnusable`), else a PATH search for
  /// `commandName` against `environment["PATH"]`.
  public func resolveExecutable(
    commandName: String, configuredExecutablePath: String?, environment: [String: String]
  ) throws -> String {
    if let configuredExecutablePath {
      guard isExecutableFile(configuredExecutablePath) else {
        throw SessionLauncherError.configuredExecutableUnusable(configuredExecutablePath)
      }
      return configuredExecutablePath
    }
    guard let resolved = pathResolver(commandName, environment) else {
      throw SessionLauncherError.executableNotFoundOnPath(commandName)
    }
    return resolved
  }

  /// Build the PTY configuration for `request` — resolves the executable, layers
  /// `request.environmentOverrides` over the real base environment (the CLAUDE_CONFIG_DIR / CODEX_HOME
  /// override hook), drops `request.removedEnvironmentPrefixes`, sets
  /// `request.protectedEnvironmentOverrides`, and points the child at `request.projectDirectory` — which must exist
  /// (`projectDirectoryMissing` otherwise). Does not spawn.
  ///
  /// `baseEnvironment`: the base the caller already read for this launch, when it built some of the
  /// request's overrides from it (the agent banner rule, a shell's) — so the whole launch rests on ONE
  /// read, even if the base switches meanwhile (a second try at a slow login shell). nil reads it here.
  public func makeConfiguration(
    for request: SessionLaunchRequest, baseEnvironment: [String: String]? = nil
  ) throws -> PTYSession.Configuration {
    #if DEBUG
      try ChildStartCheck.run(
        executable: request.configuredExecutablePath ?? request.commandName, workingFolder: request.projectDirectory)
    #endif
    guard directoryExists(request.projectDirectory) else {
      throw SessionLauncherError.projectDirectoryMissing(request.projectDirectory)
    }
    let overrides = environmentAtLaunch().merging(request.environmentOverrides) { _, requested in requested }
    let base = baseEnvironment ?? launchEnvironment.baseEnvironment
    let environment = base.merging(overrides) { _, override in override }
      .filter { variable in !request.removedEnvironmentPrefixes.contains { variable.key.hasPrefix($0) } }
      .merging(request.protectedEnvironmentOverrides) { _, protected in protected }
    let executable = try resolveExecutable(
      commandName: request.commandName, configuredExecutablePath: request.configuredExecutablePath,
      environment: environment)
    return PTYSession.Configuration(
      harnessPath: executable,
      arguments: request.arguments,
      environment: environment,
      // What every real terminal starts in (OPOST/ONLCR on): with raw output a newline did not return
      // to column 0, so shell output staircased. CLIs that want raw mode set it themselves.
      lineDiscipline: .defaultCooked,
      workingDirectory: request.projectDirectory)
  }

  /// Default PATH resolver: split `environment["PATH"]` on `:` and return the first entry where
  /// `<entry>/<commandName>` is an executable program (`isExecutableProgram`, so never a folder).
  /// Returns nil for a blank name (it would find `<entry>/`, the folder itself), if PATH is
  /// unset/empty, or if nothing matches.
  public static func searchPath(commandName: String, environment: [String: String]) -> String? {
    guard !commandName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
    guard let pathVariable = environment["PATH"], !pathVariable.isEmpty else { return nil }
    for directory in pathVariable.split(separator: ":") {
      let candidate = "\(directory)/\(commandName)"
      if isExecutableProgram(candidate) { return candidate }
    }
    return nil
  }
}
