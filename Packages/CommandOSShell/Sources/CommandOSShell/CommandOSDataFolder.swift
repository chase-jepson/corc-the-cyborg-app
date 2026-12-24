import Foundation

/// `~/Library/Application Support/CommandOS`, renamed `corc-the-cyborg` in step 6: where the app keeps its own
/// data — saved agent sessions (`agent-sessions.json`), the usage probes' working folder (`usage-probe/`) and the
/// agents' automation data (`agents/`, `messages/`, `run/`). The one place the path is built; Help and Settings
/// reveal it in Finder. Built from the system's Application Support folder, or from `NSHomeDirectory()` when there
/// is none, never a literal home path (the publication gate rejects those).
///
/// The rename (plan §4.2, T3) is `DataFolderMigration`'s one move at launch, after which a relative link at the old
/// name keeps old absolute paths working. Until the app installs a folder, `url` is where the data is NOW: the old
/// folder while it is a real folder, else the new one — the folder the launch then resolves to, in every row but
/// the move itself. It never creates anything, so a read before a deferred move can never make an empty new
/// folder (MUST-4).
///
/// A Debug build can move the whole folder for one run with `--commandos-data-folder <path>` (plan
/// §3.7, A14): a lane's live or Debug run then never writes the installed app's data, while HOME stays
/// real so Claude and Codex still sign in. The app installs it once at launch, before anything reads
/// `url`.
public enum CommandOSDataFolder {
  /// The Debug-only launch argument that moves the data folder.
  public static let overrideArgument = "--commandos-data-folder"

  /// The folder's name before the step 6 rename: where the link to the renamed folder lives after it.
  public static let oldFolderName = "CommandOS"

  /// The folder's name after the step 6 rename, and the relative target of the link at the old name.
  public static let renamedFolderName = "corc-the-cyborg"

  /// The folder under `applicationSupport` by its old name, where the data is before the rename.
  public static func url(inApplicationSupport applicationSupport: URL) -> URL {
    applicationSupport.appendingPathComponent(oldFolderName, isDirectory: true)
  }

  /// The folder under `applicationSupport` by its new name.
  public static func renamedURL(inApplicationSupport applicationSupport: URL) -> URL {
    applicationSupport.appendingPathComponent(renamedFolderName, isDirectory: true)
  }

  /// Where the data under `applicationSupport` is now (`DataFolderResolution.whereTheDataIsNow`). Looks with
  /// `lstat` only: it never follows a link and never creates anything.
  public static func currentURL(
    inApplicationSupport applicationSupport: URL, fileSystem: any DataFolderFileSystem = LiveDataFolderFileSystem()
  ) -> URL {
    let disk = DataFolderDisk.look(inApplicationSupport: applicationSupport, fileSystem: fileSystem)
    switch DataFolderResolution.whereTheDataIsNow(disk) {
    case .old: return url(inApplicationSupport: applicationSupport)
    case .new: return renamedURL(inApplicationSupport: applicationSupport)
    }
  }

  /// This Mac's folder: the one the app installed at launch, else where the data is now. Not created
  /// here: each writer creates what it needs.
  public static var url: URL { thisMac.url }

  /// This Mac's folder where the data is now, whatever the app installed.
  public static var standardURL: URL { thisMac.currentURL }

  /// This Mac's Application Support folder. A path only: nothing is read.
  public static var standardApplicationSupport: URL {
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
      ?? URL(fileURLWithPath: "\(NSHomeDirectory())/Library/Application Support", isDirectory: true)
  }

  /// True once an override is installed.
  public static var isOverridden: Bool { thisMac.isOverridden }

  /// Moves `url` to `folder` for the rest of this run. Only the first install counts, this one or
  /// `install(resolved:)`: the data folder never moves while the app runs.
  public static func install(override folder: URL) {
    thisMac.install(.override(folder))
  }

  /// Fixes `url` at the folder `DataFolderMigration` resolved (`DataFolderOutcome.folder`) for the rest of
  /// this run. Only the first install counts.
  public static func install(resolved folder: URL) {
    thisMac.install(.resolved(folder))
  }

  /// Installs `folder` the way `DataFolderLaunch.resolve` hands it over. Only the first install counts.
  public static func install(_ folder: DataFolderInstall) {
    thisMac.install(folder)
  }

  /// The override `arguments` ask for: nil when the flag is absent. The path is checked as typed, before
  /// any `URL` is made of it — `URL(fileURLWithPath:)` silently makes a relative path absolute against
  /// the current folder. A path that names a file is refused too (`isFile`, which follows links): every
  /// writer would fail inside it. A flag that can't be used is a problem, never "no override".
  public static func override(
    in arguments: [String], isFile: (String) -> Bool = CommandOSDataFolder.isFile
  ) -> Result<URL?, OverrideProblem> {
    path(after: overrideArgument, in: arguments, isFile: isFile)
  }

  /// The full path that follows `flag` in `arguments`, by `override(in:)`'s rules: nil when the flag is absent,
  /// a problem when it is given twice, glued to its value, or followed by no path, a relative path, a `.` or
  /// `..` step, or something `isFile` says is not a folder. Every launch flag that names a place reads it so.
  public static func path(
    after flag: String, in arguments: [String], isFile: (String) -> Bool = CommandOSDataFolder.isFile
  ) -> Result<URL?, OverrideProblem> {
    let flagged = arguments.indices.filter { arguments[$0].hasPrefix(flag) }
    guard let index = flagged.first else { return .success(nil) }
    guard flagged.count == 1 else { return .failure(.repeated) }
    guard arguments[index] == flag else { return .failure(.malformed(arguments[index])) }
    let valueIndex = index + 1
    guard valueIndex < arguments.count, !arguments[valueIndex].isEmpty, !arguments[valueIndex].hasPrefix("-") else {
      return .failure(.missingPath)
    }
    let raw = arguments[valueIndex]
    guard raw.hasPrefix("/") else { return .failure(.notAbsolute(raw)) }
    let components = raw.split(separator: "/")
    guard !components.isEmpty, !components.contains("."), !components.contains("..") else {
      return .failure(.unsafePath(raw))
    }
    guard !isFile(raw) else { return .failure(.notAFolder(raw)) }
    return .success(URL(fileURLWithPath: raw, isDirectory: true))
  }

  /// Whether something that is not a folder is at `path`, through any link. A missing path is not: the
  /// writers create it.
  public static func isFile(_ path: String) -> Bool {
    var isFolder: ObjCBool = false
    return FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) && !isFolder.boolValue
  }

  /// Why `--commandos-data-folder` can't be used. Each says what to pass instead.
  public enum OverrideProblem: Error, Equatable, Sendable, CustomStringConvertible {
    case missingPath
    case notAbsolute(String)
    case unsafePath(String)
    case malformed(String)
    case repeated
    case notAFolder(String)

    public var description: String { description(for: CommandOSDataFolder.overrideArgument) }

    /// What to say when `flag` (the data folder's or another place's) has this problem.
    public func description(for flag: String) -> String {
      let usage = "Pass \(flag) followed by a full path, once."
      switch self {
      case .missingPath: return "\(flag) needs a path. \(usage)"
      case .notAbsolute(let raw): return "\(raw.prefix(200)) is not a full path. \(usage)"
      case .unsafePath(let raw): return "\(raw.prefix(200)) has a . or .. step, or is the root. \(usage)"
      case .malformed(let raw): return "\(raw.prefix(200)) is not a form Corc reads. \(usage)"
      case .repeated: return "\(flag) is given more than once. \(usage)"
      case .notAFolder(let raw): return "\(raw.prefix(200)) is a file, not a folder. \(usage)"
      }
    }
  }

  private static let thisMac = DataFolderSlot(
    applicationSupport: standardApplicationSupport, fileSystem: LiveDataFolderFileSystem())
}

/// The data folder of one Application Support folder for one run: where the data is now until a folder
/// is installed, then that folder for the rest of the run. Only the first install counts (the "set
/// once" rule). `CommandOSDataFolder` holds this Mac's; a test makes its own on a folder of its own.
final class DataFolderSlot: Sendable {
  typealias Installed = DataFolderInstall

  let applicationSupport: URL
  private let fileSystem: any DataFolderFileSystem
  private let installed = SetOnceValue<Installed>()

  init(applicationSupport: URL, fileSystem: any DataFolderFileSystem) {
    self.applicationSupport = applicationSupport
    self.fileSystem = fileSystem
  }

  var url: URL { installed.value?.folder ?? currentURL }

  var currentURL: URL {
    CommandOSDataFolder.currentURL(inApplicationSupport: applicationSupport, fileSystem: fileSystem)
  }

  var isOverridden: Bool {
    if case .override = installed.value { return true }
    return false
  }

  func install(_ folder: Installed) {
    installed.setOnce(folder)
  }
}

/// The folder a run installs: the Debug override, or the folder the launch resolved.
public enum DataFolderInstall: Equatable, Sendable {
  case override(URL)
  case resolved(URL)

  public var folder: URL {
    switch self {
    case .override(let folder), .resolved(let folder): folder
    }
  }
}

/// A value set at most once, read from any thread.
private final class SetOnceValue<Value: Sendable>: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: Value?

  var value: Value? { lock.withLock { stored } }

  func setOnce(_ newValue: Value) {
    lock.withLock {
      if stored == nil { stored = newValue }
    }
  }
}
