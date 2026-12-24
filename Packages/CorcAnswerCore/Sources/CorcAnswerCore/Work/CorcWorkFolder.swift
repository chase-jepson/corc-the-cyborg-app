import Darwin
import Foundation

/// Corc's working folder (item 6): `<data folder>/corc/work`, a real folder of this user's (never a
/// link), mode 0700, checked on every call by its real path: exactly `<data folder>/corc/work`, never
/// HOME (nor above it), never inside an open project (nor around one), and in no git repository (no
/// `.git` in it or in any folder above it: inside a repository both CLIs send the repository's context,
/// review MUST-1). Anything left in it is cleared before the call by moving the folder aside and making a
/// fresh one (`renew`). Codex's `--output-last-message` file goes beside it, in `<data folder>/corc/reply`,
/// so the work folder stays empty. Both legs also get `GIT_CEILING_DIRECTORIES=<data folder>/corc`.
///
/// The trade (README): the data folder is under HOME, so the CLIs' own context sends a path with the
/// macOS user name in it (P0 F8). A neutral folder elsewhere was not cheap: `/private/tmp` is shared and
/// wiped, and the read fence denies it.
public enum CorcWorkFolder {
  public static let corcFolderName = "corc"
  public static let workFolderName = "work"
  public static let replyFolderName = "reply"
  public static let reportFileName = "agent-report.txt"
  /// A cleared work folder's name while it is removed: `stale-<uuid>`, beside the fresh one.
  static let stalePrefix = "stale-"
  /// Git stops looking for a repository here: never above Corc's own folder.
  static let gitCeilingVariable = "GIT_CEILING_DIRECTORIES"
  static let mode: mode_t = 0o700

  /// The folders one call uses, as `realpath` spells them.
  struct Prepared: Equatable, Sendable {
    let work: URL
    let reportFile: URL
    /// `<data folder>/corc`: `GIT_CEILING_DIRECTORIES` for both legs.
    let gitCeiling: String
  }

  /// Why Corc will not work there (fail closed: no call starts).
  enum Problem: Error, Equatable, Sendable {
    case dataFolderUnusable
    case notCreated(String)
    /// `work` is a link, not a folder, or not this user's.
    case notOurFolder
    case outsideTheDataFolder
    case atHome
    case inAProject
    /// The work folder or a folder above it has a `.git` entry.
    case insideAGitRepository
    /// The folder could not be moved aside to be cleared.
    case notEmpty
  }

  static func prepare(_ places: CorcPlaces) throws(Problem) -> Prepared {
    guard places.dataFolder.isFileURL, places.dataFolder.path.hasPrefix("/"),
      let data = realPath(places.dataFolder.path), isFolder(data)
    else { throw .dataFolderUnusable }
    let corc = data + "/" + corcFolderName
    try makeFolder(corc)
    try makeFolder(corc + "/" + replyFolderName)
    let work = try checkedWork(corc + "/" + workFolderName, corc: corc, places: places)
    if !isEmpty(work) { try renew(work, in: corc) }
    guard chmod(work, mode) == 0 else { throw .notCreated(workFolderName) }
    // Codex writes its report there from its own process, outside the sandbox: never through a link
    // out of the data folder, and never into the work folder.
    guard let reply = realPath(corc + "/" + replyFolderName), isInside(reply, data), reply != work,
      !isInside(reply, work)
    else { throw .outsideTheDataFolder }
    return Prepared(
      work: URL(fileURLWithPath: work, isDirectory: true),
      reportFile: URL(fileURLWithPath: reply + "/" + reportFileName), gitCeiling: corc)
  }

  /// The work folder, made if missing, then checked in this order: a real folder of this user's (not a
  /// link); its real path exactly `<data>/corc/work`; not HOME and HOME not inside it; not in or around an
  /// open project; no `.git` in it or above it.
  private static func checkedWork(_ path: String, corc: String, places: CorcPlaces) throws(Problem) -> String {
    try makeFolder(path)
    var info = stat()
    guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid() else {
      throw .notOurFolder
    }
    guard let work = realPath(path), work == path else { throw .outsideTheDataFolder }
    let home = realPath(places.homeFolder.path) ?? places.homeFolder.standardizedFileURL.path
    guard work != home, !isInside(home, work) else { throw .atHome }
    for project in places.openProjectFolders {
      let root = realPath(project.path) ?? project.standardizedFileURL.path
      guard work != root, !isInside(work, root), !isInside(root, work) else { throw .inAProject }
    }
    guard gitEntry(atOrAbove: work) == nil else { throw .insideAGitRepository }
    return work
  }

  /// The folder that holds a `.git` entry at or above Corc's work folder (`<data folder>/corc/work`, by real path),
  /// nil when none does: the case where every call fails (`insideAGitRepository`). For the words only; nothing
  /// is sent to a model.
  public static func gitRepositoryFolder(dataFolder: URL) -> String? {
    guard let data = realPath(dataFolder.path) else { return nil }
    return gitEntry(atOrAbove: data + "/" + corcFolderName + "/" + workFolderName)
  }

  /// The first folder, from `path` up to `/`, that holds a `.git` entry of any kind (a folder, or the
  /// file a worktree or a submodule has); nil when none does.
  static func gitEntry(atOrAbove path: String) -> String? {
    var folder = path
    while true {
      var info = stat()
      if lstat((folder == "/" ? "" : folder) + "/.git", &info) == 0 { return folder }
      guard folder != "/" else { return nil }
      let parent = (folder as NSString).deletingLastPathComponent
      folder = parent.isEmpty ? "/" : parent
    }
  }

  /// Empties the work folder without walking it (review SHOULD-1: one Finder `.DS_Store` must not stop
  /// every question): one `rename` moves it aside to `stale-<uuid>` in the same folder, a fresh 0700
  /// `work` takes its place, then every `stale-*` is removed (`removeItem` removes a link, never what it
  /// points to). A stale folder that cannot be removed stays outside the fence's one folder.
  private static func renew(_ work: String, in corc: String) throws(Problem) {
    guard rename(work, corc + "/" + stalePrefix + UUID().uuidString) == 0 else { throw .notEmpty }
    guard mkdir(work, mode) == 0, isFolder(work) else { throw .notCreated(workFolderName) }
    let names = (try? FileManager.default.contentsOfDirectory(atPath: corc)) ?? []
    for name in names where name.hasPrefix(stalePrefix) {
      try? FileManager.default.removeItem(atPath: corc + "/" + name)
    }
  }

  private static func isEmpty(_ folder: String) -> Bool {
    (try? FileManager.default.contentsOfDirectory(atPath: folder))?.isEmpty ?? false
  }

  /// Removes a report file a previous call left, so a call that writes none can never show it. A link or
  /// a folder there refuses.
  static func clearReport(_ prepared: Prepared) throws(Problem) {
    var info = stat()
    guard lstat(prepared.reportFile.path, &info) == 0 else {
      if errno == ENOENT { return }
      throw .notCreated(reportFileName)
    }
    guard info.st_mode & S_IFMT == S_IFREG, unlink(prepared.reportFile.path) == 0 else {
      throw .notCreated(reportFileName)
    }
  }

  /// A folder of this user's, mode 0700, made if missing (never through a link: a link stays a link
  /// and its real path is checked above).
  private static func makeFolder(_ path: String) throws(Problem) {
    if mkdir(path, mode) != 0, errno != EEXIST { throw .notCreated((path as NSString).lastPathComponent) }
    guard isFolder(path) else { throw .notCreated((path as NSString).lastPathComponent) }
  }

  static func isInside(_ path: String, _ folder: String) -> Bool {
    folder == "/" ? path != "/" : path.hasPrefix(folder + "/")
  }

  private static func isFolder(_ path: String) -> Bool {
    var info = stat()
    return stat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR && info.st_uid == getuid()
  }

  static func realPath(_ path: String) -> String? {
    guard let resolved = Darwin.realpath(path, nil) else { return nil }
    defer { free(resolved) }
    return String(cString: resolved)
  }
}
