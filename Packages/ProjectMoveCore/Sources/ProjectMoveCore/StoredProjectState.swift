import AgentStateCore
import CryptoKit
import Darwin
import Foundation
import PlaybookCore
import PlaybookRunner
import SessionPaneCore

/// The data folder the re-key reads and writes: `CommandOSDataFolder.url` (`CommandOS` or, after the rename,
/// `corc-the-cyborg`), or a test's own folder. It is a parameter, never derived here.
public struct ProjectMoveSources: Sendable, Equatable {
  /// The saved sessions' file in the data folder, as `AgentLauncher.defaultDescriptorStore()` names it (App;
  /// a test pins the two).
  public static let sessionsFileName = "agent-sessions.json"

  public let dataFolder: URL

  /// The path is kept as given: `standardizedFileURL` would drop `/private` from paths that exist only.
  public init(dataFolder: URL) {
    self.dataFolder = URL(fileURLWithPath: dataFolder.path, isDirectory: true)
  }

  public var sessionsFile: URL { dataFolder.appendingPathComponent(Self.sessionsFileName) }
  public var playbooks: PlaybookDataFolder { PlaybookDataFolder(dataFolder: dataFolder) }
  /// `messages/`, named by AgentStateCore's layout.
  public var messagesFolder: URL { dataFolder.appendingPathComponent(AgentDataLayout.messagesFolderName, isDirectory: true) }

  /// The folder of one kind of key-named folders.
  func folder(of kind: ProjectMoveFolderKind) -> URL {
    switch kind {
    case .messages: messagesFolder
    case .playbooks: playbooks.url
    }
  }

  /// `<data folder>/<relative>`.
  func url(_ relative: String) -> URL { dataFolder.appendingPathComponent(relative) }

  /// `url` relative to the data folder (every URL here is built from it), else its full path.
  func relative(_ url: URL) -> String {
    let base = dataFolder.path + "/"
    let path = url.path
    return path.hasPrefix(base) ? String(path.dropFirst(base.count)) : path
  }
}

/// A run record as stored: the record its owner read, where it is, and the SHA-256 of its bytes.
struct StoredRun {
  let record: PlaybookRunRecord
  let file: URL
  let sha256: String
}

/// What the data folder stores, read through the owners: the descriptor store, the Playbooks state and run
/// stores. A file that is there but can't be read refuses the plan: its keys can't be known.
struct StoredProjectState {
  let descriptors: [AgentSessionDescriptor]
  let sessionsSHA256: String?
  let states: PlaybookStates
  let stateSHA256: String?
  let runs: [StoredRun]
  let messageFolders: Set<String>
  let playbookFolders: Set<String>
  let heldRunsSHA256: String?
  let notes: [String]

  static func read(_ sources: ProjectMoveSources) throws(ProjectMoveError) -> StoredProjectState {
    let descriptors: [AgentSessionDescriptor]
    do {
      descriptors = try AgentSessionDescriptorStore(fileURL: sources.sessionsFile).load()
    } catch {
      throw .unreadableSessions(String(describing: error))
    }
    let folder = sources.playbooks
    let states: PlaybookStates
    switch PlaybookStateStore(folder: folder).read() {
    case .unreadable(let reason): throw .unreadableState(reason)
    case .readable(let read): states = read
    }
    let (runs, notes) = try readRuns(sources)
    return StoredProjectState(
      descriptors: descriptors, sessionsSHA256: try sha256(of: sources.sessionsFile), states: states,
      stateSHA256: try sha256(of: folder.stateFile), runs: runs,
      messageFolders: try folderNames(in: sources.messagesFolder), playbookFolders: try folderNames(in: folder.url),
      heldRunsSHA256: try sha256(of: folder.heldRunsFile), notes: notes)
  }

  /// Every run record, through the run store's own walk. A run folder with no `run.json` (a crash right
  /// after the folder was made) moves with its playbook and is noted; any other record that can't be read,
  /// and a folder that can't be listed, refuse.
  private static func readRuns(_ sources: ProjectMoveSources) throws(ProjectMoveError) -> ([StoredRun], [String]) {
    let listing = PlaybookRunStore(folder: sources.playbooks).allRuns()
    if let unlisted = listing.unlisted.first { throw .unlistedFolder(sources.relative(unlisted.folder)) }
    var notes: [String] = []
    for unreadable in listing.unreadable {
      let file = unreadable.folder.appendingPathComponent(PlaybookRunFile.run.rawValue)
      var info = stat()
      guard lstat(file.path, &info) != 0, errno == ENOENT else {
        throw .unreadableRun(sources.relative(unreadable.folder), unreadable.reason)
      }
      notes.append("A run folder has no run record and moves as it is: \(sources.relative(unreadable.folder)).")
    }
    var runs: [StoredRun] = []
    for record in listing.records {
      let file: URL
      do {
        file = try PlaybookRunStore(folder: sources.playbooks).runFolder(for: record.playbook, runID: record.runID)
          .appendingPathComponent(PlaybookRunFile.run.rawValue)
      } catch {
        throw .unreadableRun(record.runID, String(describing: error))
      }
      guard let sha = try sha256(of: file) else { throw .unreadableRun(sources.relative(file), "it is gone") }
      runs.append(StoredRun(record: record, file: file, sha256: sha))
    }
    return (runs, notes)
  }

  /// The SHA-256 of a regular file's bytes; nil when it is not there. A link or a folder in its place refuses.
  static func sha256(of url: URL) throws(ProjectMoveError) -> String? {
    guard let data = try contents(of: url) else { return nil }
    return hex(SHA256.hash(data: data))
  }

  static func contents(of url: URL) throws(ProjectMoveError) -> Data? {
    var info = stat()
    guard lstat(url.path, &info) == 0 else {
      if errno == ENOENT { return nil }
      throw .unreadableFile(url.path, ProjectMoveError.reason(errno))
    }
    guard info.st_mode & S_IFMT == S_IFREG, let data = FileManager.default.contents(atPath: url.path) else {
      throw .unreadableFile(url.path, "it is not a regular file")
    }
    return data
  }

  static func hex(_ digest: SHA256.Digest) -> String { digest.map { String(format: "%02x", $0) }.joined() }

  /// The real folders (not links, not hidden) in `folder`; none when it is not there.
  static func folderNames(in folder: URL) throws(ProjectMoveError) -> Set<String> {
    guard let listing = opendir(folder.path) else {
      if errno == ENOENT || errno == ENOTDIR { return [] }
      throw .unlistedFolder(folder.path)
    }
    defer { closedir(listing) }
    var names: Set<String> = []
    while true {
      errno = 0
      guard let entry = readdir(listing) else {
        guard errno == 0 else { throw .unlistedFolder(folder.path) }
        return names
      }
      let length = Int(entry.pointee.d_namlen)
      let name = withUnsafeBytes(of: entry.pointee.d_name) { String(decoding: $0.prefix(length), as: UTF8.self) }
      guard !name.hasPrefix(".") else { continue }
      var info = stat()
      let path = folder.appendingPathComponent(name).path
      if lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR { names.insert(name) }
    }
  }

  /// `dev:inode` of `url`, not following a link; "" when it is not there.
  static func fileID(of url: URL) -> String {
    var info = stat()
    guard lstat(url.path, &info) == 0 else { return "" }
    return "\(info.st_dev):\(info.st_ino)"
  }
}
