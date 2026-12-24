import Darwin
import Foundation

/// How a known Codex conversation is resumed, from who holds it open for writing right now.
///
/// Live facts (codex-cli 0.157.1, 2026-09-28): `codex resume <id> --no-daemon` on a conversation
/// another process holds shows "open in another app… r retry · f fork", and `f` forks into a NEW
/// conversation Corc never tracks. Without the flag, a conversation held by Codex's own
/// background server attaches cleanly to the same conversation. The server lets go ~60 s after its
/// last client leaves.
public enum CodexResumeRoute: Sendable, Equatable {
  /// Nobody holds it: resume in the pane's own process (`--no-daemon` when the CLI offers it).
  case ownProcess
  /// Codex's own background server holds it: resume through the server (no `--no-daemon`).
  case throughDaemon

  /// `holders`: every process holding the conversation's rollout or writer lock open for writing.
  /// `daemonPID`: this account's Codex server, only when verified (see `CodexDaemonRecord`). Any
  /// other holder — another Codex window, or a server Corc could not verify — throws
  /// `.conversationOpenElsewhere` rather than let Codex offer a fork.
  public static func decide(holders: Set<pid_t>, daemonPID: pid_t?) throws -> CodexResumeRoute {
    try decide(sessionID: nil, liveConversationIDs: [], holders: holders, daemonPID: daemonPID)
  }

  /// The same, but a conversation running in a Corc session right now (`liveConversationIDs`)
  /// is reported as that first (`.conversationStillRunning` — "switch to its session") before who
  /// holds it is looked at: that session's own process is a holder too.
  public static func decide(
    sessionID: String?, liveConversationIDs: Set<String>, holders: Set<pid_t>, daemonPID: pid_t?
  ) throws -> CodexResumeRoute {
    if let sessionID, liveConversationIDs.contains(sessionID) {
      throw AgentResumeError.conversationStillRunning(.codex)
    }
    if holders.isEmpty { return .ownProcess }
    if let daemonPID, holders == [daemonPID] { return .throughDaemon }
    throw AgentResumeError.conversationOpenElsewhere(.codex)
  }
}

/// `<CODEX_HOME>/app-server-daemon/daemon.pid`: which process is this account's Codex background
/// server. The pid alone could name a reused pid; it counts only while the process's kernel start
/// time equals the recorded one (verified equal, to the microsecond, on codex 0.158.0's server).
public struct CodexDaemonRecord: Sendable, Equatable {
  public let pid: pid_t
  public let startSeconds: UInt64
  public let startMicroseconds: UInt64

  public init(pid: pid_t, startSeconds: UInt64, startMicroseconds: UInt64) {
    self.pid = pid
    self.startSeconds = startSeconds
    self.startMicroseconds = startMicroseconds
  }

  private struct File: Decodable {
    struct Identity: Decodable {
      let startSeconds: UInt64
      let startMicroseconds: UInt64
    }

    let pid: Int32
    let processIdentity: Identity
  }

  public static func parse(_ data: Data) -> CodexDaemonRecord? {
    guard let file = try? JSONDecoder().decode(File.self, from: data), file.pid > 0 else { return nil }
    return CodexDaemonRecord(
      pid: file.pid, startSeconds: file.processIdentity.startSeconds,
      startMicroseconds: file.processIdentity.startMicroseconds)
  }

  public func identifies(startSeconds: UInt64, startMicroseconds: UInt64) -> Bool {
    self.startSeconds == startSeconds && self.startMicroseconds == startMicroseconds
  }

  /// This account's running server pid, or nil when there is no record or its pid is now some other
  /// process.
  public static func runningDaemonPID(codexHome: URL) -> pid_t? {
    let file = codexHome.appendingPathComponent("app-server-daemon/daemon.pid")
    guard let data = try? Data(contentsOf: file), let record = parse(data),
      let started = ProcessOpenFiles.startTime(pid: record.pid),
      record.identifies(startSeconds: started.seconds, startMicroseconds: started.microseconds)
    else { return nil }
    return record.pid
  }
}

/// After a Relaunch starts, is the pane on the conversation it was asked to resume? Codex opens the
/// resumed rollout at once (live: within 2 s, before any message), so the pane's own process tree
/// holding it confirms; holding only other conversations means Codex opened a different one.
public enum CodexResumeCheck: Sendable, Equatable {
  case pending
  case confirmed
  case differentConversation

  public static let differentConversationWarning =
    "Codex opened a different conversation (a fork?). This pane is no longer the saved one."

  public static func verdict(expectedID: String, heldIDs: Set<String>) -> CodexResumeCheck {
    if heldIDs.contains(expectedID) { return .confirmed }
    return heldIDs.isEmpty ? .pending : .differentConversation
  }

  /// Resumed through Codex's server, the pane holds nothing, so a fork shows only as a NEW rollout
  /// that records it was forked from `expectedID` (`forked_from_id`) and started at or after the
  /// launch. Its ids, sorted; empty when there is none.
  public static func forks(of expectedID: String, launchedAt: Date, in metas: [CodexSessionMeta]) -> [String] {
    Set(metas.filter { $0.forkedFromID == expectedID && $0.startedAt >= launchedAt }.map(\.id)).sorted()
  }
}

extension CodexConversationLocator {
  /// Whether `path` is conversation `id`'s rollout (`rollout-<time>-<id>.jsonl`) or its writer lock
  /// (`thread-writer-locks/<id>.lock`) — the files a process running that conversation holds.
  public static func isFile(_ path: String, ofConversation id: String) -> Bool {
    guard !id.isEmpty else { return false }
    let file = URL(fileURLWithPath: path)
    let name = file.lastPathComponent
    if name.hasPrefix("rollout-"), name.hasSuffix("-\(id).jsonl") { return true }
    return name == "\(id).lock" && file.deletingLastPathComponent().lastPathComponent == "thread-writer-locks"
  }

  /// Whether conversation `id` has a rollout file under `sessionsDirectory` (Codex's
  /// `YYYY/MM/DD/rollout-<time>-<id>.jsonl`) — what History's Resume This Session needs before it resumes
  /// it. Walks the folder; call it off the main thread.
  public static func rolloutExists(sessionsDirectory: URL, conversation id: String) -> Bool {
    rolloutFile(sessionsDirectory: sessionsDirectory, conversation: id) != nil
  }

  /// Conversation `id`'s rollout file under `sessionsDirectory`; nil when it has none. Walks the folder; call it off the main thread.
  public static func rolloutFile(sessionsDirectory: URL, conversation id: String) -> URL? {
    guard
      let files = FileManager.default.enumerator(
        at: sessionsDirectory, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])
    else { return nil }
    for case let file as URL in files where file.pathExtension == "jsonl" && isFile(file.path, ofConversation: id) {
      if (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true { return file }
    }
    return nil
  }

  /// Every process on this Mac holding conversation `id`'s rollout or writer lock open for writing.
  /// Walks every process; call it rarely.
  public static func pidsHoldingForWrite(conversation id: String) -> Set<pid_t> {
    Set(
      ProcessOpenFiles.allProcesses().filter { pid in
        ProcessOpenFiles.openFiles(pid: pid).contains { $0.isOpenForWrite && isFile($0.path, ofConversation: id) }
      })
  }
}
