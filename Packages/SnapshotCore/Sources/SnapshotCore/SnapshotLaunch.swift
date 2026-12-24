import Foundation

/// How Corc was launched: normally, or as a snapshot run. Only an explicit
/// `--commandos-snapshot <run folder>` argument selects snapshot mode; a malformed one is refused
/// rather than falling back to a normal launch, which would open windows on screen.
public enum SnapshotLaunch: Equatable, Sendable {
  case normal
  case snapshot(SnapshotRun)
  case invalid(String)

  public static let flag = "--commandos-snapshot"

  public static func parse(arguments: [String]) -> SnapshotLaunch {
    // arguments[0] is the executable.
    let rest = Array(arguments.dropFirst())
    let positions = rest.indices.filter { rest[$0] == flag }
    guard let position = positions.first else { return .normal }
    guard positions.count == 1 else { return .invalid("\(flag) is given more than once") }
    let valueIndex = position + 1
    guard valueIndex < rest.count, !rest[valueIndex].hasPrefix("-") else {
      return .invalid("\(flag) needs the run folder after it")
    }
    let path = rest[valueIndex]
    guard path.hasPrefix("/") else { return .invalid("\(flag) needs an absolute run folder, not \"\(path)\"") }
    return .snapshot(SnapshotRun(root: URL(fileURLWithPath: SnapshotIsolation.canonical(path), isDirectory: true)))
  }
}

/// The run folder's fixed layout. `Scripts/snapshot.sh` creates it and points the process's home
/// there (`CFFIXED_USER_HOME`); the app reads the spec, keeps its defaults, and writes PNGs inside it.
public struct SnapshotRun: Equatable, Sendable {
  public let root: URL

  public init(root: URL) {
    self.root = root
  }

  /// Optional; a missing file means `SnapshotSpec.standard`.
  public var specURL: URL { root.appendingPathComponent("spec.json", isDirectory: false) }
  /// The process's home for the run: Application Support, `~/.claude` lookups and the fixture projects
  /// (`~/projects/<name>`) live here.
  public var homeURL: URL { root.appendingPathComponent("home", isDirectory: true) }
  /// PNGs and `manifest.json`.
  public var outputURL: URL { root.appendingPathComponent("out", isDirectory: true) }
  /// An absolute-path defaults suite: `UserDefaults(suiteName:)` keeps it in
  /// `<root>/prefs/dev.commandos.snapshot.plist`, never in `~/Library/Preferences`.
  public var defaultsSuitePath: String {
    root.appendingPathComponent("prefs", isDirectory: true).appendingPathComponent("dev.commandos.snapshot").path
  }

  /// The folders the run creates inside itself (the home's contents aside); they must not exist when
  /// it starts (`SnapshotIsolation`).
  public static let createdFolders = ["out", "prefs", "tmp"]

  /// The run's spec: the file if there is one, else the standard spec.
  public func loadSpec(fileManager: FileManager = .default) throws -> SnapshotSpec {
    guard fileManager.fileExists(atPath: specURL.path) else { return .standard }
    return try SnapshotSpec.decode(from: Data(contentsOf: specURL))
  }
}
