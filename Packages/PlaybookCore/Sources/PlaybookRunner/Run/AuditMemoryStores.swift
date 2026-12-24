import Darwin
import Foundation
import WorktreeCore

/// The memory check (plan §3.3 steps 7 and 10, A14 as amended by C1 and O4). It looks only at stores
/// that ONLY the audit can write (Codex's is `CodexThreadStore`). Claude's: its folder keyed to the
/// copy's own path, `<config home>/projects/<copy key>/` (and the launch folder's key, when the project is a
/// subfolder). The copy's path is new, so no other session uses that key; a write there means the
/// CLI kept a transcript or memory it was told not to (`--no-session-persistence`, `--restricted`
/// and the memory off-switches). Shared stores (`~/.claude/projects/<main repo>/memory`, where Claude
/// keys memory — PB0 V8) are never checked: Chase's own sessions write there all day, so every run
/// would read as a breach. PB0 V8's proof of the off-switches guards those.
public enum AuditMemoryStores {
  /// More entries than this in one store reads as "changed" whatever they are.
  static let entryLimit = 5_000

  /// Claude's folder name for a working folder: the path with every character other than an ASCII
  /// letter or digit turned into `-` (`/private/tmp/a.worktrees/x` → `-private-tmp-a-worktrees-x`).
  public static func claudeProjectKey(_ path: String) -> String {
    String(path.unicodeScalars.map { scalar -> Character in
      let isPlain = ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar) || ("0"..."9").contains(scalar)
      return isPlain ? Character(scalar) : "-"
    })
  }

  /// The audit-only stores of a run in `copy`, for an account whose config home is `configHome`.
  public static func auditOnlyStores(configHome: String, copy: CreatedWorktree) -> [URL] {
    let projects = URL(fileURLWithPath: configHome, isDirectory: true).appendingPathComponent("projects", isDirectory: true)
    let keys = [copy.path, copy.launchDirectory].map(claudeProjectKey)
    return Array(Set(keys)).sorted().map { projects.appendingPathComponent($0, isDirectory: true) }
  }

  /// What is in each store now: nothing (absent), or every entry's relative path, type, size,
  /// modification time and inode.
  public static func snapshot(_ stores: [URL]) -> MemorySnapshot {
    MemorySnapshot(stores: stores.map { MemorySnapshot.Store(path: $0.path, entries: entries(in: $0)) })
  }

  /// What changed in an audit-only store between two snapshots. A store that says it could not be
  /// read after the run is a problem itself (Codex's, PP8 #5); one that could not be read before it
  /// is compared with no entries.
  public static func problems(before: MemorySnapshot, after: MemorySnapshot) -> [String] {
    check(before: before, after: after).map(\.text)
  }

  /// `problems` by kind: a store that could not be read after the run was not seen to change.
  static func check(before: MemorySnapshot, after: MemorySnapshot) -> [FenceProblem] {
    let baselines = before.stores.map { ($0.path, $0.readProblem == nil ? $0.entries : []) }
    let earlier = Dictionary(baselines) { first, _ in first }
    return after.stores.compactMap { store in
      if let readProblem = store.readProblem {
        return .unchecked(readProblem, subject: store.subject ?? "the audit's own memory folder")
      }
      guard (earlier[store.path] ?? nil) != store.entries else { return nil }
      return .changed(
        store.changeProblem
          ?? "The audit wrote to its own transcript or memory folder (\(URL(fileURLWithPath: store.path).lastPathComponent)).")
    }
  }

  /// nil when the store is not there.
  private static func entries(in store: URL) -> [String]? {
    var info = stat()
    guard lstat(store.path, &info) == 0 else { return nil }
    var entries = [fingerprint("", info)]
    guard info.st_mode & S_IFMT == S_IFDIR else { return entries }
    guard let walker = FileManager.default.enumerator(atPath: store.path) else { return entries + ["<unreadable>"] }
    while let relative = walker.nextObject() as? String {
      guard entries.count <= entryLimit else { return entries + ["<more>"] }
      var entry = stat()
      guard lstat(store.appendingPathComponent(relative).path, &entry) == 0 else { continue }
      entries.append(fingerprint(relative, entry))
    }
    return entries.sorted()
  }

  private static func fingerprint(_ relative: String, _ info: stat) -> String {
    let modified = Int64(info.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(info.st_mtimespec.tv_nsec)
    return "\(relative)\u{0}\(info.st_mode)\u{0}\(info.st_size)\u{0}\(modified)\u{0}\(info.st_ino)"
  }
}

/// The audit-only stores at one moment.
public struct MemorySnapshot: Codable, Equatable, Sendable {
  public struct Store: Codable, Equatable, Sendable {
    public let path: String
    /// nil: the store is not there (or, with `readProblem`, could not be read).
    public let entries: [String]?
    /// What a change here means, in the run's words; nil: Claude's copy-keyed folder.
    public var changeProblem: String? = nil
    /// Why a store that must be read could not be: a problem itself after the run (fail closed).
    public var readProblem: String? = nil
    /// What a run's reason calls the store when it could not be read; nil: "the audit's own memory
    /// folder".
    public var subject: String? = nil
  }

  public let stores: [Store]
}
