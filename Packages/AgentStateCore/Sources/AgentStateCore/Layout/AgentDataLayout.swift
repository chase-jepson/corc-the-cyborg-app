import Darwin
import Foundation

/// Every path of the agent automation under Corc's data folder (plan §3.7):
///
/// ```text
/// <data folder>/                      ~/Library/Application Support/CommandOS, or the Debug-only override (A14)
///   agents/<agent-id>/
///     agent.lock                      the agent's writer lock: one Corc writes an agent
///     journal/lineage.log             generations, conversation ids, rotation phases, the cutover CAS
///     signals.jsonl                   hook and status-line projections; rolled once to signals.1.jsonl at 8 MB
///     handoffs/<gen>-<time>.md        saved handoffs (kickoffs end in -kickoff.md)
///     replies/<gen>-<token>.reply     a Stop's whole reply, kept until the app takes it (`ReplyCaptureStore`)
///   messages/<project-key>/
///     ledger.lock                     the ledger's writer lock
///     ledger.log                      message states (CAS, write-ahead)
///   run/agent.lock                    held by the process that owns the bridge
///   run/agent.sock                    the bridge socket; a /private/tmp fallback when the path is too long
///   codex-message-tools-file.json     whether Corc wrote its file in each Codex folder (CX2), never kept there
/// ```
///
/// The root is injected, never derived from HOME here: a Debug build with an isolated data folder (A14)
/// and the helpers it starts — which get the root as an argument — agree on one place, and Claude still
/// signs in with the real HOME. Every folder made here is 0700, every file 0600.
public struct AgentDataLayout: Sendable, Equatable {
  public static let agentsFolderName = "agents"
  public static let messagesFolderName = "messages"
  public static let runFolderName = "run"
  public static let agentLockFileName = "agent.lock"
  public static let journalFolderName = "journal"
  public static let signalsFileName = "signals.jsonl"
  public static let rolledSignalsFileName = "signals.1.jsonl"
  public static let handoffsFolderName = "handoffs"
  public static let repliesFolderName = "replies"
  public static let ledgerLockFileName = "ledger.lock"
  public static let bridgeLockFileName = "agent.lock"
  public static let socketFileName = "agent.sock"
  public static let codexProfileRecordFileName = "codex-message-tools-file.json"
  /// `signals.jsonl` is rolled once when it reaches this size.
  public static let signalsCapBytes = 8 * 1024 * 1024
  /// How many next-millisecond names `writeHandoff` tries before it gives up.
  static let handoffNameAttempts = 1_000

  /// Corc's data folder: `CommandOSDataFolder.url`, the Debug override, or a test's own folder.
  public let dataFolder: URL

  /// Refuses a relative path, an empty one, or one with a `.` or `..` component. `URL(fileURLWithPath:)`
  /// has already made a relative path full by then, so a parser of a typed path (the Debug override)
  /// checks the raw string itself.
  public init(dataFolder: URL) throws {
    let path = dataFolder.path
    guard path.hasPrefix("/") else { throw AgentDataError.notAbsolute(path) }
    let components = path.split(separator: "/")
    guard !components.isEmpty, !components.contains("."), !components.contains("..") else {
      throw AgentDataError.unsafePath(path)
    }
    self.dataFolder = URL(fileURLWithPath: "/" + components.joined(separator: "/"), isDirectory: true)
  }

  // MARK: Agents

  public var agentsFolder: URL { folder(Self.agentsFolderName, in: dataFolder) }

  public func agentFolder(_ agent: AgentID) -> URL { folder(agent.description, in: agentsFolder) }

  public func agentLockFile(_ agent: AgentID) -> URL { file(Self.agentLockFileName, in: agentFolder(agent)) }

  public func journalFolder(_ agent: AgentID) -> URL { folder(Self.journalFolderName, in: agentFolder(agent)) }

  public func lineageFile(_ agent: AgentID) -> URL {
    file(JournalStream.lineage.fileName, in: journalFolder(agent))
  }

  public func signalsFile(_ agent: AgentID) -> URL { file(Self.signalsFileName, in: agentFolder(agent)) }

  public func rolledSignalsFile(_ agent: AgentID) -> URL { file(Self.rolledSignalsFileName, in: agentFolder(agent)) }

  public func handoffsFolder(_ agent: AgentID) -> URL { folder(Self.handoffsFolderName, in: agentFolder(agent)) }

  public func repliesFolder(_ agent: AgentID) -> URL { folder(Self.repliesFolderName, in: agentFolder(agent)) }

  /// `handoffs/<gen>-<UTC time to the millisecond>.md`, or `…-kickoff.md` for a kickoff.
  public func handoffFile(_ agent: AgentID, generation: Generation, savedAt: Date, kind: HandoffKind) -> URL {
    let name = "\(generation)-\(Self.timestamp(savedAt))\(kind.fileSuffix).md"
    return file(name, in: handoffsFolder(agent))
  }

  // MARK: Messages

  public var messagesFolder: URL { folder(Self.messagesFolderName, in: dataFolder) }

  public func messageFolder(_ project: ProjectKey) -> URL { folder(project.rawValue, in: messagesFolder) }

  public func ledgerFile(_ project: ProjectKey) -> URL {
    file(JournalStream.ledger.fileName, in: messageFolder(project))
  }

  public func ledgerLockFile(_ project: ProjectKey) -> URL { file(Self.ledgerLockFileName, in: messageFolder(project)) }

  // MARK: Bridge

  public var runFolder: URL { folder(Self.runFolderName, in: dataFolder) }

  /// The bridge's own lock (A14): only its holder serves, binds or removes the socket.
  public var bridgeLockFile: URL { file(Self.bridgeLockFileName, in: runFolder) }

  // MARK: Corc's Codex file

  /// The record of Corc's file in each Codex folder (`CodexMessageToolsProfileStore`). Lives here, never in `CODEX_HOME`.
  public var codexProfileRecordFile: URL { file(Self.codexProfileRecordFileName, in: dataFolder) }

  // MARK: Making folders and opening journals

  /// `agents/<id>/`, its `journal/`, `handoffs/` and `replies/`, each 0700.
  public func makeAgentFolders(_ agent: AgentID) throws {
    try PrivateFiles.makeFolders(upTo: journalFolder(agent), under: dataFolder)
    try PrivateFiles.makeFolders(upTo: handoffsFolder(agent), under: dataFolder)
    try PrivateFiles.makeFolders(upTo: repliesFolder(agent), under: dataFolder)
  }

  public func makeMessageFolder(_ project: ProjectKey) throws {
    try PrivateFiles.makeFolders(upTo: messageFolder(project), under: dataFolder)
  }

  public func makeRunFolder() throws {
    try PrivateFiles.makeFolders(upTo: runFolder, under: dataFolder)
  }

  /// The agent's journal, as its writer if no other process holds `agent.lock`, else read-only.
  public func openAgentJournal(_ agent: AgentID) throws -> FileEventJournal {
    try makeAgentFolders(agent)
    return try FileEventJournal.open(folder: journalFolder(agent), lockFile: agentLockFile(agent))
  }

  /// The project's message ledger journal, as its writer if no other process holds `ledger.lock`.
  public func openMessageJournal(_ project: ProjectKey) throws -> FileEventJournal {
    try makeMessageFolder(project)
    return try FileEventJournal.open(folder: messageFolder(project), lockFile: ledgerLockFile(project))
  }

  /// Writes a handoff or kickoff whole (0600, flushed, renamed into place) and returns its file. A saved
  /// one is never replaced: a second one in the same millisecond takes the next millisecond's name.
  @discardableResult
  public func writeHandoff(
    _ text: String, agent: AgentID, generation: Generation, savedAt: Date, kind: HandoffKind
  ) throws -> URL {
    try PrivateFiles.makeFolders(upTo: handoffsFolder(agent), under: dataFolder)
    let first = savedAt.milliseconds
    let names = (0..<Int64(Self.handoffNameAttempts)).lazy.map { step in
      self.handoffFile(agent, generation: generation, savedAt: Date(milliseconds: first + step), kind: kind).lastPathComponent
    }
    return try PrivateFiles.writeNew(Data(text.utf8), in: handoffsFolder(agent), toFirstFreeOf: names)
  }

  // MARK: Projects

  /// Throws `insideProject` when the data folder is a project folder or lies inside one: agent data
  /// (handoffs, messages) must never land in a project, where Git or an agent could pick it up. Inside
  /// by path, or by identity: a project that is one of the data folder's existing folders by device and
  /// inode (a firmlink or any other second spelling). I1a calls this at launch and whenever a project
  /// is added.
  public func checkOutside(projectRoots: [URL]) throws {
    let data = CanonicalPath.of(dataFolder)
    let enclosing = CanonicalPath.existingFolderIDs(enclosing: dataFolder.path)
    for root in projectRoots {
      let project = CanonicalPath.of(root)
      let isSameFolder = CanonicalPath.fileID(project).map(enclosing.contains) ?? false
      if CanonicalPath.isPath(data, inside: project) || isSameFolder {
        throw AgentDataError.insideProject(dataFolder: data, project: project)
      }
    }
  }

  // MARK: Helpers

  private func folder(_ name: String, in parent: URL) -> URL {
    parent.appendingPathComponent(name, isDirectory: true)
  }

  private func file(_ name: String, in parent: URL) -> URL {
    parent.appendingPathComponent(name, isDirectory: false)
  }

  /// `yyyyMMdd-HHmmss-SSS` in UTC, to the nearest millisecond.
  static func timestamp(_ date: Date) -> String {
    let milliseconds = date.milliseconds
    var seconds = time_t(milliseconds / 1000)
    var parts = tm()
    gmtime_r(&seconds, &parts)
    let fraction = milliseconds % 1000
    return String(
      format: "%04d%02d%02d-%02d%02d%02d-%03lld", parts.tm_year + 1900, parts.tm_mon + 1, parts.tm_mday,
      parts.tm_hour, parts.tm_min, parts.tm_sec, fraction)
  }
}

/// What a file in `handoffs/` holds.
public enum HandoffKind: Sendable, Equatable {
  /// The predecessor's handoff (or the one Corc built when the agent could not write one).
  case handoff
  /// The kickoff the successor started with.
  case kickoff

  var fileSuffix: String {
    switch self {
    case .handoff: ""
    case .kickoff: "-kickoff"
    }
  }
}
