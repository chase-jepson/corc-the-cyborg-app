#if DEBUG
import Darwin
import Foundation

/// The Debug-only rehearsal flags (plan §4.2, RN2 #4 and #7). Their names are in `Scripts/debug-hook-names.txt`:
/// a Release build compiles none of this file, `check-debug-hooks.sh` refuses a Release build that names them, and
/// a Release launch refuses every `--corc-` flag (`DataFolderLaunchPlan.releaseRefusal`) but one:
/// `--corc-move-project`, MV2's headless re-key, which `CommandOSMain` runs first, before that refusal.
public enum DataFolderRehearsalFlags {
  /// `--corc-migration-root <folder>`: the launch resolves, and may move, the data folder inside this fake
  /// Application Support folder instead of this Mac's.
  public static let migrationRoot = "--corc-migration-root"
  /// `--corc-defaults-suite <path>`: the app's defaults go to the suite at this path, as a snapshot run's do.
  public static let defaultsSuite = "--corc-defaults-suite"

  /// The fake Application Support folder `arguments` name; nil without the flag.
  public static func migrationRoot(
    in arguments: [String], isFile: (String) -> Bool = CommandOSDataFolder.isFile
  ) -> Result<URL?, CommandOSDataFolder.OverrideProblem> {
    CommandOSDataFolder.path(after: migrationRoot, in: arguments, isFile: isFile)
  }

  /// The defaults suite's path `arguments` name (a suite path, like a snapshot run's: `UserDefaults` adds
  /// `.plist`); nil without the flag.
  public static func defaultsSuite(in arguments: [String]) -> Result<String?, CommandOSDataFolder.OverrideProblem> {
    CommandOSDataFolder.path(after: defaultsSuite, in: arguments, isFile: { _ in false }).map { $0?.path }
  }

  /// Why the defaults suite at `suite` can't be used, or nil (review-rn2 L3): it is this app's own Release or
  /// Debug domain (`DataFolderOtherApp.bundleIdentifiers`) in one of `preferences`, as written or through
  /// links, with or without the `.plist` that `UserDefaults` adds. Checked before the suite is opened, so
  /// nothing is read or written. `preferences` has no default: the App passes `thisMacPreferences`, a test
  /// a fake folder.
  public static func refusal(ofDefaultsSuite suite: String, preferences: [URL]) -> DataFolderLaunchProblem? {
    let domains = preferences.flatMap { folder in
      DataFolderOtherApp.bundleIdentifiers.map { folder.appendingPathComponent("\($0).plist").path }
    }
    let files = [suite, suite + ".plist"].map(resolved)
    let isOwn = domains.map(resolved).contains { domain in files.contains(domain) }
    return isOwn ? .defaultsSuiteIsThisMac(suite) : nil
  }

  /// This Mac's Preferences folders: this run's home's, and the account's real one, from the account database
  /// (a run under another home still never uses the real domain).
  public static var thisMacPreferences: [URL] {
    var homes = [NSHomeDirectory()]
    if let account = getpwuid(getuid()), let home = account.pointee.pw_dir { homes.append(String(cString: home)) }
    return homes.map {
      URL(fileURLWithPath: $0, isDirectory: true).appendingPathComponent("Library/Preferences", isDirectory: true)
    }
  }

  /// `path` through every link, lowercased (this Mac's volume ignores case): the file's own `realpath`, else its
  /// folder's with the name added, for a file not made yet; else as written.
  private static func resolved(_ path: String) -> String {
    let written = URL(fileURLWithPath: path).standardizedFileURL.path
    if let real = realpath(written, nil) {
      defer { free(real) }
      return String(cString: real).lowercased()
    }
    let folder = (written as NSString).deletingLastPathComponent
    guard let real = realpath(folder, nil) else { return written.lowercased() }
    defer { free(real) }
    return (String(cString: real) as NSString).appendingPathComponent((written as NSString).lastPathComponent).lowercased()
  }
}

/// Why a Debug launch's data-folder flags can't be used. The launch stops: falling back to this Mac's folder is
/// what the flags exist to prevent.
public enum DataFolderLaunchProblem: Error, Equatable, Sendable, CustomStringConvertible {
  /// The data folder override and the migration root together: two folders for one run.
  case overrideAndMigrationRoot
  /// The migration root is this Mac's own Application Support folder (through any link): the rehearsal would
  /// move the real data folder.
  case migrationRootIsThisMac(String)
  /// The defaults suite is this app's own Release or Debug domain (through any link): the rehearsal would read
  /// and write the real settings.
  case defaultsSuiteIsThisMac(String)

  public var description: String {
    switch self {
    case .overrideAndMigrationRoot:
      return "Pass \(CommandOSDataFolder.overrideArgument) or \(DataFolderRehearsalFlags.migrationRoot), not both."
    case .migrationRootIsThisMac(let path):
      return "\(path.prefix(200)) is this Mac's own Application Support folder. "
        + "Pass \(DataFolderRehearsalFlags.migrationRoot) a fake one."
    case .defaultsSuiteIsThisMac(let path):
      return "\(path.prefix(200)) is this Mac's own Corc settings. Pass \(DataFolderRehearsalFlags.defaultsSuite) a fake one."
    }
  }
}

extension DataFolderLaunchPlan {
  /// A Debug launch (§4.2's table): the override's folder, never a move; a snapshot run's own folder; the
  /// migration under `migrationRoot` only — and the theme switch only with `hasOwnDefaults` too (a defaults
  /// suite of the run's own); else where the data is now on `thisMac`, never a move and never a switch.
  public static func debug(
    thisMac: URL, isSnapshot: Bool, override: URL?, migrationRoot: URL?, hasOwnDefaults: Bool
  ) -> Result<DataFolderLaunchPlan, DataFolderLaunchProblem> {
    if override != nil && migrationRoot != nil { return .failure(.overrideAndMigrationRoot) }
    if let override {
      return .success(DataFolderLaunchPlan(kind: .debugOverride(override), in: thisMac, switchesTheme: false))
    }
    if isSnapshot { return .success(snapshot(thisMac: thisMac)) }
    guard let migrationRoot else {
      return .success(DataFolderLaunchPlan(kind: .debugWithoutMigrationRoot, in: thisMac, switchesTheme: false))
    }
    if isSameFolder(migrationRoot, thisMac) { return .failure(.migrationRootIsThisMac(migrationRoot.path)) }
    return .success(DataFolderLaunchPlan(kind: .migrating, in: migrationRoot, switchesTheme: hasOwnDefaults))
  }

  /// Whether `a` and `b` name one folder: as written, or through links (`realpath`, when both exist).
  private static func isSameFolder(_ a: URL, _ b: URL) -> Bool {
    let first = a.standardizedFileURL.path
    let second = b.standardizedFileURL.path
    // Without regard to case: this Mac's volume ignores it, and one refusal too many costs nothing.
    if first.lowercased() == second.lowercased() { return true }
    guard let realFirst = realpath(first, nil) else { return false }
    defer { free(realFirst) }
    guard let realSecond = realpath(second, nil) else { return false }
    defer { free(realSecond) }
    return String(cString: realFirst).lowercased() == String(cString: realSecond).lowercased()
  }
}
#endif
