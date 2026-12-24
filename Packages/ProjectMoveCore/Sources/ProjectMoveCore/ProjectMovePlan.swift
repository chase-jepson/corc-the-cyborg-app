import AgentStateCore
import Foundation
import PlaybookRunner

/// Everything the re-key will change in the data folder (plan §4.12), computed from what is stored before
/// anything moves. It holds no time and no folder that is about to move, only stored values, their hashes
/// and the message keys the dry run made, so `--go` (carrying those keys) computes the same plan from the
/// same stored data: a different SHA-256 means the stored data changed in between (B4). Every list is sorted.
public struct ProjectMovePlan: Codable, Equatable, Sendable {
  public static let currentFormat = 2

  public let format: Int
  public let move: ProjectMove
  /// `messages/<old key>/` and `playbooks/<old key>/` renamed to the new key.
  public let folderMoves: [ProjectMoveFolder]
  /// An old key whose folder is not there: listed, never guessed.
  public let missingFolders: [ProjectMoveMissingFolder]
  /// The files rewritten: the saved sessions, the Playbooks state, each run record.
  public let fileChanges: [ProjectMoveFileChange]
  /// The SHA-256 of `playbooks/held-runs.json`, which is DELETED (the launch sweep rebuilds it, B2); nil
  /// when there is none or no playbook moves.
  public let heldRunsIndexSHA256: String?
  /// The App's own defaults (MV2's part): planned here so the hash covers them.
  public let defaults: [ProjectMoveDefaultsChange]
  /// Every old key: what the residue scan looks for.
  public let oldKeys: [ProjectMoveOldKey]
  /// Each stored project root in a moved folder with its message keys, made by the dry run while the old
  /// folder is there. `--go` takes these and never makes an old key again: `ProjectKey` resolves a path on
  /// disk, and once the folder moved the old path is gone (another spelling of it would get another key).
  public let messageKeys: [ProjectMoveMessageKey]
  /// What is stored in the lanes' folder, which moves without a re-key: it reads as missing after the move.
  public let leftBehind: [ProjectMoveLeftBehind]
  /// Plain notes for the dry run's list.
  public let notes: [String]

  public init(
    move: ProjectMove, folderMoves: [ProjectMoveFolder], missingFolders: [ProjectMoveMissingFolder],
    fileChanges: [ProjectMoveFileChange], heldRunsIndexSHA256: String?, defaults: [ProjectMoveDefaultsChange],
    oldKeys: [ProjectMoveOldKey], messageKeys: [ProjectMoveMessageKey] = [], leftBehind: [ProjectMoveLeftBehind] = [],
    notes: [String]
  ) {
    format = Self.currentFormat
    self.move = move
    self.folderMoves = folderMoves.sorted()
    self.missingFolders = missingFolders.sorted()
    self.fileChanges = fileChanges.sorted()
    self.heldRunsIndexSHA256 = heldRunsIndexSHA256
    self.defaults = defaults.sorted()
    self.oldKeys = Array(Set(oldKeys)).sorted()
    self.messageKeys = Array(Set(messageKeys)).sorted()
    self.leftBehind = Array(Set(leftBehind)).sorted()
    self.notes = notes.sorted()
  }

  /// Nothing to change: a second run after a complete one.
  public var isEmpty: Bool {
    folderMoves.isEmpty && fileChanges.isEmpty && heldRunsIndexSHA256 == nil && defaults.isEmpty
  }
}

/// The two key-named folders of the data folder.
public enum ProjectMoveFolderKind: String, Codable, Sendable, Comparable {
  /// `messages/<ProjectKey>/`: a project's message ledger (AgentStateCore).
  case messages
  /// `playbooks/<PlaybookDataFolder.projectKey>/`: a project's playbook runs and ledgers (PlaybookCore).
  case playbooks

  /// The folder's name in the data folder, from its owner.
  public var folderName: String {
    switch self {
    case .messages: AgentDataLayout.messagesFolderName
    case .playbooks: PlaybookDataFolder.folderName
    }
  }

  public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

public struct ProjectMoveFolder: Codable, Equatable, Hashable, Sendable, Comparable {
  public let kind: ProjectMoveFolderKind
  public let from: String
  public let to: String
  /// The stored project paths that gave the old key.
  public let projects: [String]
  /// The folder's device and inode when the plan was made: a folder put in its place changes the plan.
  public let fileID: String

  public var relativeFrom: String { kind.folderName + "/" + from }
  public var relativeTo: String { kind.folderName + "/" + to }

  public static func < (lhs: Self, rhs: Self) -> Bool { (lhs.kind, lhs.from) < (rhs.kind, rhs.from) }
}

public struct ProjectMoveMissingFolder: Codable, Equatable, Hashable, Sendable, Comparable {
  public let kind: ProjectMoveFolderKind
  public let key: String
  public let projects: [String]

  public static func < (lhs: Self, rhs: Self) -> Bool { (lhs.kind, lhs.key) < (rhs.kind, rhs.key) }
}

public enum ProjectMoveFileKind: String, Codable, Sendable, Comparable {
  case savedSessions
  case playbookState
  case runRecord

  public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// One rewritten file. `path` is where it is now and `pathAfter` where it is once the folders moved (a run
/// record moves with its playbook folder), both relative to the data folder.
public struct ProjectMoveFileChange: Codable, Equatable, Sendable, Comparable {
  public let kind: ProjectMoveFileKind
  public let path: String
  public let pathAfter: String
  /// The SHA-256 of the file's bytes now.
  public let sha256: String
  public let fields: [ProjectMoveFieldChange]

  public init(kind: ProjectMoveFileKind, path: String, pathAfter: String, sha256: String, fields: [ProjectMoveFieldChange]) {
    self.kind = kind
    self.path = path
    self.pathAfter = pathAfter
    self.sha256 = sha256
    self.fields = fields.sorted()
  }

  public static func < (lhs: Self, rhs: Self) -> Bool { (lhs.kind, lhs.path) < (rhs.kind, rhs.path) }
}

public struct ProjectMoveFieldChange: Codable, Equatable, Sendable, Comparable {
  /// Which field: `<descriptor id> project.url`, `playbook.repository`, ….
  public let field: String
  public let before: String
  public let after: String

  public init(field: String, before: String, after: String) {
    self.field = field
    self.before = before
    self.after = after
  }

  public static func < (lhs: Self, rhs: Self) -> Bool { (lhs.field, lhs.before) < (rhs.field, rhs.before) }
}

/// One App default (MV2): its key and its value before and after, each in the App's own text form.
public struct ProjectMoveDefaultsChange: Codable, Equatable, Sendable, Comparable {
  public let key: String
  public let before: String
  public let after: String

  public init(key: String, before: String, after: String) {
    self.key = key
    self.before = before
    self.after = after
  }

  public static func < (lhs: Self, rhs: Self) -> Bool { lhs.key < rhs.key }
}

public struct ProjectMoveOldKey: Codable, Equatable, Hashable, Sendable, Comparable {
  public let kind: ProjectMoveFolderKind
  public let key: String

  public static func < (lhs: Self, rhs: Self) -> Bool { (lhs.kind, lhs.key) < (rhs.kind, rhs.key) }
}

/// One stored project root in a moved folder and its message ledger's keys (`ProjectKey`): `old` as the
/// owner made it in the dry run, from the path on disk; `new` as the owner will make it once the folder is
/// moved (`--go` checks it then). The same when the root resolves outside the moved folders.
public struct ProjectMoveMessageKey: Codable, Equatable, Hashable, Sendable, Comparable {
  public let project: String
  public let old: String
  public let new: String

  public init(project: String, old: String, new: String) {
    self.project = project
    self.old = old
    self.new = new
  }

  public static func < (lhs: Self, rhs: Self) -> Bool { (lhs.project, lhs.old) < (rhs.project, rhs.old) }
}

/// A stored project in the lanes' folder (`ProjectMove.oldLanesRoot`), listed by the dry run, not re-keyed.
public struct ProjectMoveLeftBehind: Codable, Equatable, Hashable, Sendable, Comparable {
  public enum Kind: String, Codable, Sendable, Comparable {
    case savedSession
    case recentProject
    case playbook
    case runRecord

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
  }

  public let kind: Kind
  public let project: String

  public static func < (lhs: Self, rhs: Self) -> Bool { (lhs.kind, lhs.project) < (rhs.kind, rhs.project) }
}

/// What the App's defaults add to the plan (MV2's glue, with the App's own key constants): the project
/// paths they store (the recents and the last project, whose message keys must move too) and their
/// changes, made with `ProjectMove.rewrite`.
public struct ProjectMoveDefaults: Codable, Equatable, Sendable {
  public let projectPaths: [String]
  public let changes: [ProjectMoveDefaultsChange]

  public init(projectPaths: [String], changes: [ProjectMoveDefaultsChange]) {
    self.projectPaths = projectPaths
    self.changes = changes
  }

  public static let none = ProjectMoveDefaults(projectPaths: [], changes: [])
}
