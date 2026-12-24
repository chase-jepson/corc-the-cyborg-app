#if DEBUG
import CommandOSShell
import Darwin
import Foundation

/// Debug builds only (Codex automation plan 2026-11-01, CX0, A9): `--corc-codex-home <folder>` makes `<folder>` the
/// personal Codex account's home and drops the work account, so every Codex child a Debug run starts — its panes,
/// the version, help and notice checks, sign-in, usage, Corc's answers, playbooks — gets that folder as
/// `CODEX_HOME`, never the owner's (`AgentToolchain.codexTestHome`). Read from the launch arguments once; never
/// stored. A Release build compiles none of this file, `check-debug-hooks.sh` refuses a Release build that names it,
/// and a Release launch refuses every `--corc-` flag (`DataFolderLaunchPlan.releaseRefusal`).
///
/// The folder must hold a marker file (`markerName`), which the setup step made: that closes wrong folders such as
/// `~/.claude`, which no rule about Codex homes names. Every child gets the RESOLVED path, and before each child starts
/// (`ChildStartCheck`) `recheck` runs, a home swapped during a run stopping the run, and a Codex child's folder passes
/// `launchRefusal`. A normal run installs no check and sees none of this. Live runs add
/// `Scripts/codex-test-home-guard.sh` on top (the same marker, mode 700, no link or second name out, the tripwire).
public enum CodexTestHomeFlag {
  public static let argument = "--corc-codex-home"
  /// A regular file in the test home, never a link. `Scripts/codex-test-home-guard.sh` asks for the same one.
  public static let markerName = ".corc-codex-test-home"

  /// The test home `arguments` name, checked and RESOLVED (every link gone); nil without the flag. `realHomes`: every
  /// real Codex account home, found or not, that the test home must not be, link to, sit inside or hold
  /// (`withAccountHome`).
  public static func home(in arguments: [String], realHomes: [String]) -> Result<String?, CodexTestHomeProblem> {
    switch CommandOSDataFolder.path(after: argument, in: arguments) {
    case .failure(let problem): return .failure(.flag(problem))
    case .success(nil): return .success(nil)
    case .success(let folder?):
      if let problem = refusal(of: folder.path, realHomes: realHomes) { return .failure(problem) }
      guard let resolved = resolvedPath(folder.path) else { return .failure(.noFolder(folder.path)) }
      return .success(resolved)
    }
  }

  /// Why `home` can't be the test home, or nil. Each real home is compared with `home` through every link, by device
  /// and inode, never by spelling (this Mac's volume ignores case, and a link may sit in any step): `home` must not be
  /// it or sit inside it, and must not hold it. A real home that is not there refuses nothing. One that is a link to
  /// nothing, or that can't be looked at for any other reason, is a refusal: where that account's Codex writes is
  /// unknown.
  public static func refusal(of home: String, realHomes: [String]) -> CodexTestHomeProblem? {
    guard isFolder(home), case .found(let homeChain) = chain(home), let homeIdentity = homeChain.first else {
      return .noFolder(home)
    }
    for real in realHomes {
      switch chain(real) {
      case .notThere:
        if isLink(real) { return .realHomeLinksNowhere(real) }
      case .unreadable:
        return .realHomeUnreadable(real)
      case .found(let realChain):
        guard let realIdentity = realChain.first else { return .realHomeUnreadable(real) }
        if homeChain.contains(realIdentity) { return .realHome(home) }
        if realChain.contains(homeIdentity) { return .holdsRealHome(home) }
      }
    }
    return hasMarker(home) ? nil : .noMarker(home)
  }

  /// `homes` as given, and the same folder names under the account database's home: a run under another `HOME`
  /// still refuses the real ones.
  public static func withAccountHome(_ homes: [String]) -> [String] {
    guard let account = getpwuid(getuid()), let directory = account.pointee.pw_dir else { return homes }
    let accountHome = String(cString: directory)
    let names = homes.map { ($0 as NSString).lastPathComponent }
    let more = names.map { (accountHome as NSString).appendingPathComponent($0) }
    return homes + more.filter { !homes.contains($0) }
  }

  // MARK: The check before each child

  /// What a test home was at launch: the entry itself, with no link followed.
  public struct Identity: Equatable, Sendable {
    let device: dev_t
    let inode: ino_t
  }

  /// The identity of the entry at `path` (a link's own, when it is one); nil when nothing is there.
  public static func identity(of path: String) -> Identity? {
    var info = stat()
    guard lstat(path, &info) == 0 else { return nil }
    return Identity(device: info.st_dev, inode: info.st_ino)
  }

  /// Why the test home at `home` (the resolved path) can no longer be used, or nil. It runs before each child starts:
  /// the same entry must still be there — not replaced, not turned into a link — and `refusal` must still pass.
  public static func recheck(home: String, identity launch: Identity, realHomes: [String]) -> CodexTestHomeProblem? {
    guard identity(of: home) == launch else { return .changedDuringRun(home) }
    return refusal(of: home, realHomes: realHomes)
  }

  // MARK: Where Codex may run

  /// Whether a child's `executable` (a path, or a pane's command name) is Codex.
  public static func isCodex(executable: String, codexExecutablePath: String) -> Bool {
    if (executable as NSString).lastPathComponent == "codex" { return true }
    guard !codexExecutablePath.isEmpty, let real = resolvedPath(executable) else { return false }
    return real == resolvedPath(codexExecutablePath)
  }

  /// Why Codex must not run in `folder` in a test-home run, or nil (review-cx0-d1 MED-2). Codex loads the
  /// `.codex/config.toml` of each folder on its project walk, and a real Codex home on that walk is read as a layer: a
  /// launch folder of `~`, a `.git` in `~`, or `project_root_markers` in a config it reads, Corc's own file too (which
  /// sends the walk to `/`). A read leaves no trace the guard's tripwire can see, and `CodexLayerSkip` keeps Corc's own readers off it, so
  /// nothing else would tell. A folder that isn't there is nil: the launch says so itself. A walk that can't be finished
  /// is a refusal.
  public static func launchRefusal(folder: String, codexHome: String, realHomes: [String]) -> CodexTestHomeProblem? {
    launchRefusal(
      folder: folder, codexHome: codexHome, realHomes: realHomes,
      systemConfigs: [CodexThreadUnloadDelay.systemConfig, CodexThreadUnloadDelay.managedConfig],
      isForcedConfig: CodexThreadUnloadDelay.isForcedConfig)
  }

  /// `systemConfigs` and `isForcedConfig`: tests give their own.
  static func launchRefusal(
    folder: String, codexHome: String, realHomes: [String], systemConfigs: [String], isForcedConfig: () -> Bool
  ) -> CodexTestHomeProblem? {
    guard let real = resolvedPath(folder) else { return nil }
    let configs = CodexThreadUnloadDelay.accountConfigs(codexHome: codexHome) + systemConfigs
    let namesMarkers =
      isForcedConfig() || configs.contains { CodexThreadUnloadDelay.reading(configAt: $0).namesRootMarkers ?? true }
    guard let layers = CodexThreadUnloadDelay.projectFolders(from: real, namesRootMarkers: namesMarkers) else {
      return .projectWalkCut(folder)
    }
    let skip = CodexLayerSkip(realHomes: realHomes)
    return layers.first(where: skip.skips(folder:)).map { .launchReachesRealHome(folder: folder, layer: $0) }
  }

  // MARK: Identity

  private enum Chain {
    case found([Identity])
    case notThere
    case unreadable
  }

  /// The identity of `path`'s folder (every link resolved) and of each folder above it, up to `/`. `notThere` only for
  /// "no such file"; any other failure (no permission, too many links) is `unreadable`.
  private static func chain(_ path: String) -> Chain {
    guard let resolved = realpath(path, nil) else { return errno == ENOENT ? .notThere : .unreadable }
    defer { free(resolved) }
    var current = String(cString: resolved)
    var identities: [Identity] = []
    while true {
      guard let identity = identity(of: current) else { return .unreadable }
      identities.append(identity)
      if current == "/" { return .found(identities) }
      current = (current as NSString).deletingLastPathComponent
    }
  }

  private static func resolvedPath(_ path: String) -> String? {
    guard let resolved = realpath(path, nil) else { return nil }
    defer { free(resolved) }
    return String(cString: resolved)
  }

  private static func isFolder(_ path: String) -> Bool {
    var isFolder: ObjCBool = false
    return FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) && isFolder.boolValue
  }

  private static func isLink(_ path: String) -> Bool {
    var info = stat()
    return lstat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFLNK
  }

  /// The marker: a regular file, never a link.
  private static func hasMarker(_ home: String) -> Bool {
    var info = stat()
    let path = (home as NSString).appendingPathComponent(markerName)
    return lstat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG
  }
}

/// Why `--corc-codex-home` can't be used. The launch stops: falling back to the owner's Codex home is what the flag
/// exists to prevent.
public enum CodexTestHomeProblem: Error, Equatable, Sendable, CustomStringConvertible {
  /// The flag's own form (`CommandOSDataFolder.path(after:in:isFile:)`'s rules).
  case flag(CommandOSDataFolder.OverrideProblem)
  /// No folder there.
  case noFolder(String)
  /// It is a real Codex account home, links to one, or sits inside one.
  case realHome(String)
  /// A real Codex account home sits inside it.
  case holdsRealHome(String)
  /// A real Codex account home is a link to nothing.
  case realHomeLinksNowhere(String)
  /// A real Codex account home can't be looked at, so nothing can be said about it.
  case realHomeUnreadable(String)
  /// The folder holds no marker file: it was not set up as a test home.
  case noMarker(String)
  /// The test home is not the folder it was at launch.
  case changedDuringRun(String)
  /// Codex's project walk from this folder reaches a real Codex account home.
  case launchReachesRealHome(folder: String, layer: String)
  /// Codex's project walk from this folder can't be finished, so nothing can say what it reaches.
  case projectWalkCut(String)

  public var description: String {
    let usage = "Pass \(CodexTestHomeFlag.argument) a test folder of its own."
    switch self {
    case .flag(let problem): return problem.description(for: CodexTestHomeFlag.argument)
    case .noFolder(let path): return "There is no folder at \(path.prefix(200)). \(usage)"
    case .realHome(let path): return "\(path.prefix(200)) is a real Codex account's home, or inside one. \(usage)"
    case .holdsRealHome(let path): return "\(path.prefix(200)) holds a real Codex account's home. \(usage)"
    case .realHomeLinksNowhere(let path):
      return "\(path.prefix(200)) is a link to nothing, so Corc can't tell where that account's Codex writes. \(usage)"
    case .realHomeUnreadable(let path):
      return "Corc can't look at \(path.prefix(200)), so it can't tell a test folder from that account's Codex home. \(usage)"
    case .noMarker(let path):
      return "\(path.prefix(200)) has no \(CodexTestHomeFlag.markerName) file, so it was not set up as a test home. \(usage)"
    case .changedDuringRun(let path):
      return "The Codex test home \(path.prefix(200)) is not the folder it was when Corc started. Corc stops."
    case .launchReachesRealHome(let folder, let layer):
      return "Corc won't start Codex in \(folder.prefix(200)) on a test home: Codex would read "
        + "\(layer.prefix(200))/.codex/config.toml, a real Codex account's config, as a project layer. "
        + "Use a project with its own git root, outside that folder."
    case .projectWalkCut(let folder):
      return "Corc won't start Codex in \(folder.prefix(200)) on a test home: it can't tell which folders Codex "
        + "would read as project layers."
    }
  }
}
#endif
