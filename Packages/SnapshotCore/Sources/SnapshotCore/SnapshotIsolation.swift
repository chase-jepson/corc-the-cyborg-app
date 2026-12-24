import Foundation

/// What the snapshot process sees about where its state would go. Read once at launch, before
/// anything reads or writes a default or a file. Paths are as the disk resolves them (symlinks
/// followed, `SnapshotPaths.resolved`), so a symlink cannot point a run's state somewhere else.
public struct SnapshotEnvironmentFacts: Equatable, Sendable {
  /// `Bundle.main.bundleIdentifier`: `UserDefaults.standard` and saved window state are keyed by it.
  public let bundleIdentifier: String?
  /// `NSHomeDirectory()`: the data folder and every `~/…` lookup hang off it.
  public let homeDirectory: String
  /// The user-domain Application Support folder (`CommandOSDataFolder`'s parent).
  public let applicationSupportDirectory: String
  /// Where the app's own defaults go for this run (`AppDefaults`).
  public let defaultsSuitePath: String
  /// The run folder; nil when it resolves to itself.
  public let resolvedRunRoot: String?
  /// The user's real home, from the account database — never the run's home.
  public let accountHome: String
  /// The run folder or home, when either is itself a symlink.
  public let symlinks: [String]
  /// What the run's home already holds at launch; it must be empty.
  public let homeEntries: [String]
  /// Which of the folders the run creates (`SnapshotRun.createdFolders`) already exist.
  public let preexisting: [String]

  public init(
    bundleIdentifier: String?, homeDirectory: String, applicationSupportDirectory: String, defaultsSuitePath: String,
    resolvedRunRoot: String? = nil, accountHome: String, symlinks: [String] = [], homeEntries: [String] = [],
    preexisting: [String] = []
  ) {
    self.bundleIdentifier = bundleIdentifier
    self.homeDirectory = homeDirectory
    self.applicationSupportDirectory = applicationSupportDirectory
    self.defaultsSuitePath = defaultsSuitePath
    self.resolvedRunRoot = resolvedRunRoot
    self.accountHome = accountHome
    self.symlinks = symlinks
    self.homeEntries = homeEntries
    self.preexisting = preexisting
  }
}

/// The guard every snapshot run passes before it builds anything: it must not be able to read or
/// write the real app's state — the `dev.commandos.app` defaults domain, saved agent sessions in
/// Application Support, recents, saved window state. Each broken rule is one refusal; the run starts
/// only when there are none.
public enum SnapshotIsolation {
  /// The real app's bundle identifier, and so its defaults domain.
  public static let realBundleIdentifier = "dev.commandos.app"
  /// Every run folder lives under here (`Scripts/snapshot.sh`).
  public static let runFolderParent = "/private/tmp/commandos-snapshot"

  public static func refusals(run: SnapshotRun, facts: SnapshotEnvironmentFacts) -> [String] {
    let root = canonical(facts.resolvedRunRoot ?? run.root.path)
    let home = canonical(root + "/home")
    var refusals: [String] = []
    if !isInside(root, parent: runFolderParent) {
      refusals.append("the run folder \(root) is not inside \(runFolderParent)")
    }
    for link in facts.symlinks {
      refusals.append("\(link) is a symlink; the run folder and its home must be real folders")
    }
    // The run writes into its home and creates these folders; anything already there — a planted
    // symlink to a real folder — could send those writes elsewhere.
    if !facts.homeEntries.isEmpty {
      refusals.append(
        "the run's home is not empty (\(facts.homeEntries.sorted().joined(separator: ", "))); it must start empty")
    }
    if !facts.preexisting.isEmpty {
      refusals.append(
        "the run folder already has \(facts.preexisting.sorted().joined(separator: ", ")); the run creates them itself")
    }
    if facts.accountHome.isEmpty {
      refusals.append("the account's real home is unknown, so the run's home cannot be told apart from it")
    } else if canonical(facts.homeDirectory) == canonical(facts.accountHome) {
      refusals.append("the home folder \(facts.homeDirectory) is the account's real home")
    }
    switch facts.bundleIdentifier {
    case nil:
      refusals.append("the app has no bundle identifier, so its defaults domain is unknown")
    case realBundleIdentifier?:
      refusals.append(
        "the bundle identifier is \(realBundleIdentifier): its defaults and saved window state are the real app's "
          + "(run the snapshot copy that Scripts/snapshot.sh makes)")
    default:
      break
    }
    if canonical(facts.homeDirectory) != home {
      refusals.append("the home folder is \(facts.homeDirectory), not the run's \(home) (set CFFIXED_USER_HOME)")
    }
    if !isInside(canonical(facts.applicationSupportDirectory), parent: root) {
      refusals.append("Application Support \(facts.applicationSupportDirectory) is outside the run folder")
    }
    if !isInside(canonical(facts.defaultsSuitePath), parent: root) {
      refusals.append("the defaults suite \(facts.defaultsSuitePath) is outside the run folder")
    }
    return refusals
  }

  /// `path` with `.`/`..` resolved, no trailing slash, and the `/tmp` and `/var` aliases spelled
  /// out (`NSHomeDirectory()` reports `/tmp/...` for a home under `/private/tmp`). Pure: never touches
  /// the disk.
  public static func canonical(_ path: String) -> String {
    var components: [Substring] = []
    for component in path.split(separator: "/") {
      switch component {
      case ".": continue
      case "..": _ = components.popLast()
      default: components.append(component)
      }
    }
    if let first = components.first, ["tmp", "var", "etc"].contains(first) {
      components.insert("private", at: 0)
    }
    return "/" + components.joined(separator: "/")
  }

  /// Strictly inside: the parent itself does not count.
  static func isInside(_ path: String, parent: String) -> Bool {
    let parent = canonical(parent)
    return canonical(path).hasPrefix(parent + "/")
  }
}
