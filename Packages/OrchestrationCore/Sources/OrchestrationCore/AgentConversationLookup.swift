import Foundation

/// The first line (`session_meta`) of one Codex rollout file — just the fields needed to find the
/// conversation a Corc pane started.
public struct CodexSessionMeta: Sendable, Equatable {
  public let id: String
  public let cwd: String
  public let startedAt: Date
  /// `"exec"` for `codex exec` runs; interactive sessions use other values.
  public let source: String?
  /// `"user"` for a top-level thread; other values (e.g. sub-agents) are not resumable targets.
  public let threadSource: String?
  /// The conversation this one was forked from (`forked_from_id`), if any.
  public let forkedFromID: String?

  public init(
    id: String, cwd: String, startedAt: Date, source: String?, threadSource: String?, forkedFromID: String? = nil
  ) {
    self.id = id
    self.cwd = cwd
    self.startedAt = startedAt
    self.source = source
    self.threadSource = threadSource
    self.forkedFromID = forkedFromID
  }
}

public enum CodexConversationMatch: Sendable, Equatable {
  case found(String)
  case none
  case ambiguous([String])
}

/// Codex cannot be told a session id at launch (verified `codex --help`, codex-cli 0.156.1 and
/// 0.157.1), so the conversation a pane started is found afterwards: the interactive, top-level rollout
/// in the pane's folder that started while the pane ran and that no other session holds or could hold.
/// More than one candidate is reported as ambiguous — never guessed.
///
/// The evidence is the pane's own process writing the rollout. codex-cli 0.157 writes it from a
/// shared background server instead unless launched with `--no-daemon` (see `CodexCLIHelp`), so
/// Corc always passes that flag when the CLI offers it. A rollout the shared server holds is
/// never taken as a pane's: it could as well belong to a Codex the user runs outside Corc.
public enum CodexConversationLocator {
  /// Rollout timestamps and Corc's launch stamp come from different clocks and moments; a session
  /// may record its start a little before the pane's own stamp.
  public static let clockSkew: TimeInterval = 5

  public static func match(
    _ metas: [CodexSessionMeta], projectDirectory: String, from start: Date, until end: Date,
    claims: CodexClaims
  ) -> CodexConversationMatch {
    let folder = normalizedFolder(projectDirectory)
    let earliest = start.addingTimeInterval(-clockSkew)
    var canonicalCwds: [String: String] = [:]
    for cwd in Set(metas.map(\.cwd)) { canonicalCwds[cwd] = normalizedFolder(cwd) }
    let candidates = metas.filter { meta in
      canonicalCwds[meta.cwd] == folder
        && meta.startedAt >= earliest && meta.startedAt <= end
        && isResumable(meta)
        && !claims.claimedIDs.contains(meta.id)
    }
    let unique = Array(Set(candidates.map(\.id))).sorted()
    switch unique.count {
    case 0: return .none
    case 1:
      // One candidate, but another unidentified session was running when it started: it could be
      // theirs just as well as this session's.
      let isContested = candidates.contains { meta in
        claims.competingWindows.contains { window in
          meta.startedAt >= window.start.addingTimeInterval(-clockSkew) && meta.startedAt <= window.end
        }
      }
      return isContested ? .ambiguous(unique) : .found(unique[0])
    default: return .ambiguous(unique)
    }
  }

  /// Which conversation a Codex session started, decided while it runs (or just after it exits).
  /// While `processIsLive`, ONLY the rollout its own process tree holds open for writing
  /// (`openMetas`) counts — exactly one resumable, unclaimed one binds; more than one is ambiguous;
  /// none binds nothing yet. A folder guess while it runs could take a conversation started outside
  /// Corc in the same folder, for good. Only the final look after exit (`processIsLive` false,
  /// window ending at the exit) falls back to `match` over the folder's rollouts. `claims` nil (the
  /// saved sessions could not be read) never binds: a claimed id could slip through.
  public static func bind(
    openMetas: [CodexSessionMeta], folderMetas: [CodexSessionMeta], projectDirectory: String,
    from start: Date, until end: Date, claims: CodexClaims?, processIsLive: Bool
  ) -> CodexConversationMatch {
    guard let claims else { return .none }
    let held = Set(openMetas.filter { isResumable($0) && !claims.claimedIDs.contains($0.id) }.map(\.id)).sorted()
    switch held.count {
    case 0:
      guard !processIsLive else { return .none }
      return match(folderMetas, projectDirectory: projectDirectory, from: start, until: end, claims: claims)
    case 1: return .found(held[0])
    default: return .ambiguous(held)
    }
  }

  /// The ids of every rollout any process on this Mac holds open for writing — conversations running
  /// right now somewhere (e.g. a Codex started outside Corc). The final folder look excludes
  /// them. Walks every process once; call it rarely.
  public static func idsOfRolloutsHeldOpenForWriting() -> Set<String> {
    Set(rolloutMetas(openBy: ProcessOpenFiles.allProcesses()).map(\.id))
  }

  /// The `session_meta` of every Codex rollout file (`rollout-*.jsonl`) that `root` or any of its
  /// descendants holds open for writing.
  public static func metasOfOpenRollouts(heldBy root: pid_t) -> [CodexSessionMeta] {
    rolloutMetas(openBy: ProcessOpenFiles.processTree(root: root))
  }

  /// The Codex rollout files (`rollout-*.jsonl`) that `root` or any of its descendants holds open for
  /// writing: the file a running Codex pane writes its turns to (core-three I1b #1).
  public static func pathsOfOpenRollouts(heldBy root: pid_t) -> [String] {
    rolloutPaths(openBy: ProcessOpenFiles.processTree(root: root))
  }

  /// The `session_meta` of the rollout at `path` (its first line); nil while it can't be read.
  public static func sessionMeta(atPath path: String) -> CodexSessionMeta? {
    sessionMeta(firstLineOf: URL(fileURLWithPath: path))
  }

  private static func rolloutMetas(openBy pids: [pid_t]) -> [CodexSessionMeta] {
    rolloutPaths(openBy: pids).compactMap { sessionMeta(firstLineOf: URL(fileURLWithPath: $0)) }
  }

  private static func rolloutPaths(openBy pids: [pid_t]) -> [String] {
    let paths = Set(pids.flatMap(ProcessOpenFiles.openFiles(pid:)).filter(\.isOpenForWrite).map(\.path))
    return paths.sorted().filter { path in
      let file = URL(fileURLWithPath: path)
      return file.lastPathComponent.hasPrefix("rollout-") && file.pathExtension == "jsonl"
    }
  }

  /// An interactive, top-level conversation — not a `codex exec` run or a sub-agent thread.
  public static func isResumable(_ meta: CodexSessionMeta) -> Bool {
    meta.source != "exec" && (meta.threadSource ?? "user") == "user"
  }

  /// Folder identity for every folder comparison here and in `CodexClaims` (see `CanonicalFolder`).
  static func normalizedFolder(_ path: String) -> String {
    CanonicalFolder.path(path)
  }

  /// Reads the `session_meta` line of every `rollout-*.jsonl` under `sessionsDirectory` modified at or
  /// after `modifiedSince`. Unreadable or unrecognized files are skipped.
  public static func readMetas(sessionsDirectory: URL, modifiedSince: Date) -> [CodexSessionMeta] {
    let keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey]
    guard
      let files = FileManager.default.enumerator(
        at: sessionsDirectory, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
    else { return [] }
    var metas: [CodexSessionMeta] = []
    for case let file as URL in files
    where file.lastPathComponent.hasPrefix("rollout-") && file.pathExtension == "jsonl" {
      let values = try? file.resourceValues(forKeys: Set(keys))
      guard values?.isRegularFile == true, (values?.contentModificationDate ?? .distantPast) >= modifiedSince,
        let meta = sessionMeta(firstLineOf: file)
      else { continue }
      metas.append(meta)
    }
    return metas
  }

  private struct RolloutLine: Decodable {
    struct Payload: Decodable {
      let id: String
      let timestamp: String
      let cwd: String
      let source: String?
      let threadSource: String?
      let forkedFromID: String?

      enum CodingKeys: String, CodingKey {
        case id, timestamp, cwd, source
        case threadSource = "thread_source"
        case forkedFromID = "forked_from_id"
      }

      init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        timestamp = try container.decode(String.self, forKey: .timestamp)
        cwd = try container.decode(String.self, forKey: .cwd)
        // `source` is an object for sub-agent threads; only a plain string is kept.
        source = try? container.decodeIfPresent(String.self, forKey: .source)
        threadSource = try? container.decodeIfPresent(String.self, forKey: .threadSource)
        forkedFromID = try? container.decodeIfPresent(String.self, forKey: .forkedFromID)
      }
    }

    let type: String
    let payload: Payload
  }

  /// The first line only — rollout files grow large; the metadata is always line one.
  private static func sessionMeta(firstLineOf file: URL) -> CodexSessionMeta? {
    guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
    defer { try? handle.close() }
    var line = Data()
    while let chunk = try? handle.read(upToCount: 64 * 1_024), !chunk.isEmpty {
      if let newline = chunk.firstIndex(of: UInt8(ascii: "\n")) {
        line.append(chunk[chunk.startIndex..<newline])
        break
      }
      line.append(chunk)
    }
    guard let decoded = try? JSONDecoder().decode(RolloutLine.self, from: line),
      decoded.type == "session_meta", let startedAt = parseTimestamp(decoded.payload.timestamp)
    else { return nil }
    return CodexSessionMeta(
      id: decoded.payload.id, cwd: decoded.payload.cwd, startedAt: startedAt,
      source: decoded.payload.source, threadSource: decoded.payload.threadSource,
      forkedFromID: decoded.payload.forkedFromID)
  }

  private static func parseTimestamp(_ text: String) -> Date? {
    let fractional = ISO8601DateFormatter()
    fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return fractional.date(from: text) ?? ISO8601DateFormatter().date(from: text)
  }
}

/// Claude takes the session id at launch (`--session-id <uuid>`), so the only question at Relaunch is
/// whether that conversation was ever saved (Claude writes it once the first message is sent) —
/// `<config dir>/projects/<any project folder>/<id>.jsonl`.
public enum ClaudeConversationLocator {
  public static func transcriptExists(configDirectory: URL, sessionID: String) -> Bool {
    // An id is a bare file name; anything path-like could point outside the projects folder.
    guard !sessionID.isEmpty, !sessionID.contains("/"), !sessionID.hasPrefix(".") else { return false }
    let projects = configDirectory.appendingPathComponent("projects", isDirectory: true)
    let folders = (try? FileManager.default.contentsOfDirectory(atPath: projects.path)) ?? []
    return folders.contains { folder in
      FileManager.default.fileExists(
        atPath: projects.appendingPathComponent(folder).appendingPathComponent("\(sessionID).jsonl").path)
    }
  }
}
