import CryptoKit
import Darwin
import Foundation
import PlaybookCore

/// Where Playbooks keeps its own data (plan §3.1): `<CommandOS data folder>/playbooks/`. Reports hold
/// real paths and possibly secrets a security audit found, so every folder is mode 0700 and every file
/// 0600, and nothing here is ever in a repository.
///
/// ```text
/// playbooks/state.json                       every playbook's state, plus Pause All
/// playbooks/scheduler.lock                   the cross-process scheduler lock (A7)
/// playbooks/held-runs.json                   the runs that may hold a copy (`HeldRunIndex`)
/// playbooks/<project-key>/<id>/ledger.json   the playbook's findings across runs
/// playbooks/<project-key>/<id>/runs/<run id>/run.json, report.md, findings.json, prompt.md, agent.log
/// ```
public struct PlaybookDataFolder: Sendable, Equatable {
  public static let folderName = "playbooks"
  public static let stateFileName = "state.json"
  public static let lockFileName = "scheduler.lock"
  public static let heldRunsFileName = "held-runs.json"
  public static let ledgerFileName = "ledger.json"
  public static let runsFolderName = "runs"
  static let folderMode: mode_t = 0o700
  static let fileMode: mode_t = 0o600
  /// The project folder's name is cut to this in a project key; the hash keeps keys apart.
  static let projectNameLimit = 40
  static let projectHashCharacters = 8

  /// `<data folder>/playbooks`.
  public let url: URL

  /// `dataFolder`: Corc's data folder (`CommandOSDataFolder.url`), or a test's own folder.
  public init(dataFolder: URL) {
    url = dataFolder.appendingPathComponent(Self.folderName, isDirectory: true)
  }

  public var stateFile: URL { url.appendingPathComponent(Self.stateFileName) }
  public var lockFile: URL { url.appendingPathComponent(Self.lockFileName) }
  public var heldRunsFile: URL { url.appendingPathComponent(Self.heldRunsFileName) }

  /// `<project-key>/<id>`: one playbook's ledger and runs.
  public func playbookFolder(for key: PlaybookKey) -> URL {
    url.appendingPathComponent(Self.projectKey(for: key), isDirectory: true)
      .appendingPathComponent(key.id, isDirectory: true)
  }

  public func ledgerFile(for key: PlaybookKey) -> URL {
    playbookFolder(for: key).appendingPathComponent(Self.ledgerFileName)
  }

  public func runsFolder(for key: PlaybookKey) -> URL {
    playbookFolder(for: key).appendingPathComponent(Self.runsFolderName, isDirectory: true)
  }

  /// The project's canonical path: the repository's main worktree plus the project's subfolder.
  public static func projectPath(for key: PlaybookKey) -> String {
    let subpath = key.projectSubpath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    return subpath.isEmpty ? key.repository : key.repository + "/" + subpath
  }

  /// `<folder name>-<first 8 hex of SHA-256 of the canonical project path>` (plan §3.1). The name is
  /// for people; the hash keeps two projects with one folder name apart. The name keeps only
  /// letters, digits, `.`, `_` and `-`, and never starts with a dot.
  public static func projectKey(for key: PlaybookKey) -> String {
    let path = projectPath(for: key)
    let digest = SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
    return safeName((path as NSString).lastPathComponent) + "-" + digest.prefix(projectHashCharacters)
  }

  private static func safeName(_ name: String) -> String {
    let kept = name.unicodeScalars.map { scalar -> Character in
      let isPlain = ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar) || ("0"..."9").contains(scalar)
        || "._-".unicodeScalars.contains(scalar)
      return isPlain ? Character(scalar) : "-"
    }
    let trimmed = String(kept).drop { $0 == "." }.prefix(projectNameLimit)
    return trimmed.isEmpty ? "project" : String(trimmed)
  }

  // MARK: Folders

  /// Makes `folder` and every folder between `url`'s parent and it, each mode 0700. The data folder
  /// itself (`url`'s parent) must already be a folder or is made 0700 too. An existing folder must be
  /// a real folder, not a link: a link would send reports somewhere else. Our own folders are set to
  /// 0700 if an older build left them wider.
  func makeFolders(upTo folder: URL) throws {
    // Plain paths, never `standardizedFileURL`: it drops `/private` only from paths that exist, so a
    // folder not made yet would read as outside its own parent.
    let base = url.deletingLastPathComponent().path
    let target = folder.path
    let components = target.split(separator: "/")
    guard target == url.path || target.hasPrefix(url.path + "/"), !components.contains(".."), !components.contains(".")
    else { throw PlaybookStoreError.outsideDataFolder(target) }
    try makeFolder(base, isOurs: false)
    var path = base
    for component in target.dropFirst(base.count).split(separator: "/") {
      path += "/" + component
      try makeFolder(path, isOurs: true)
    }
  }

  private func makeFolder(_ path: String, isOurs: Bool) throws {
    if mkdir(path, Self.folderMode) == 0 { return }
    let made = errno
    if made == ENOENT, !isOurs {
      try FileManager.default.createDirectory(
        atPath: path, withIntermediateDirectories: true, attributes: [.posixPermissions: Self.folderMode])
      return
    }
    guard made == EEXIST else { throw PlaybookStoreError.writeFailed(path, made) }
    var info = stat()
    // Corc's own data folder may be a link; a Playbooks folder may not.
    let status = isOurs ? lstat(path, &info) : stat(path, &info)
    guard status == 0, info.st_mode & S_IFMT == S_IFDIR else { throw PlaybookStoreError.notAFolder(path) }
    if isOurs, info.st_mode & 0o777 != Self.folderMode, chmod(path, Self.folderMode) != 0 {
      throw PlaybookStoreError.writeFailed(path, errno)
    }
  }
}

/// Why a Playbooks store could not read or write. `description` is the plain reason the window shows.
public enum PlaybookStoreError: Error, Equatable, Sendable, CustomStringConvertible {
  /// `state.json` is there but cannot be used: nothing runs, and it is never overwritten, until Move
  /// Aside and Start Fresh (A15).
  case unreadableState(String)
  /// Move Aside was asked for a `state.json` that reads fine (or is not there).
  case stateIsReadable
  /// This process does not hold the scheduler lock (A7): it writes nothing.
  case lockNotHeld
  case unreadableLedger(String)
  case unreadableRun(String)
  /// A run id that is not one the run store gives out (a path trick, a typo).
  case invalidRunID(String)
  case notAFolder(String)
  case outsideDataFolder(String)
  case writeFailed(String, Int32)

  public var description: String {
    switch self {
    case .unreadableState(let reason): "The Playbooks state file can't be read: \(reason)"
    case .stateIsReadable: "The Playbooks state file reads fine, so it was not moved aside."
    case .lockNotHeld: "Another copy of Corc runs the schedules, so this one changes nothing."
    case .unreadableLedger(let reason): "The findings ledger can't be read: \(reason)"
    case .unreadableRun(let reason): "A run record can't be read: \(reason)"
    case .invalidRunID(let id): "\(id.prefix(40)) is not a run id."
    case .notAFolder(let path): "\(path) is not a folder."
    case .outsideDataFolder(let path): "\(path) is outside the Playbooks data folder."
    case .writeFailed(let path, let code): "Could not write \(path): \(String(cString: strerror(code)))."
    }
  }
}
