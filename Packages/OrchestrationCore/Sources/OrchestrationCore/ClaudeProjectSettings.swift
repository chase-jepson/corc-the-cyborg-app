import CommandOSShell
import Darwin
import Foundation

/// Whether Claude 2.1.295 shows its trust dialog again for a folder trusted only from a folder above
/// (review-f3b SHOULD-2): it does when the folder's own settings widen what Claude may do. Read from its
/// code, and live: Claude's own "don't ask again" allow rules in an untracked `settings.local.json`
/// brought no dialog. This reader errs toward "asks again" where it can't weigh a file as Claude does:
/// - `.claude/settings.json` (the folder's, and its repository top's — stricter than Claude, which reads
///   the folder's only): allow rules, extra folders (`permissions.additionalDirectories`), or extra
///   marketplaces.
/// - `.claude/settings.local.json` (the folder's, and its repository's main top's — where Claude reads it,
///   also for a linked worktree): extra marketplaces; allow rules or extra folders only for a file Claude
///   takes as tracked (`localTracking`, its own check).
/// - `.mcp.json` in the folder and EVERY folder above it but `/` — Claude merges them all (review-f3b
///   delta D-MF1): a server with a header helper.
/// - Any of these files that is there but can't be read for sure: not a JSON object, or a key written
///   twice (`JSONDuplicateKeys`: Foundation keeps the first, Claude the last; review-f3b delta S2).
enum ClaudeProjectSettings {
  /// What Claude makes of whether git tracks a folder's `.claude/settings.local.json`.
  enum LocalTracking: Sendable, Equatable {
    case untracked
    case tracked
    /// Git couldn't say ("not a git repository"): Claude counts it as untracked.
    case indeterminate
  }

  /// `folder`: the launch folder's real path; `top`: its repository's top; `mainTop`: that top's project
  /// key (the main repository's top for a linked worktree). `tracking` is Claude's own check.
  static func asksAgain(
    folder: String, top: String?, mainTop: String?, tracking: (String) -> LocalTracking = { localTracking(in: $0) }
  ) -> Bool {
    for directory in unique([folder, top]) {
      switch object(at: directory, ".claude/settings.json") {
      case .unreadable: return true
      case .object(let settings) where widensPermissions(settings) || hasMarketplaces(settings): return true
      default: break
      }
    }
    let localFolders = unique([folder, mainTop])
    var widensLocally = false
    for directory in localFolders {
      switch object(at: directory, ".claude/settings.local.json") {
      case .unreadable: return true
      case .object(let settings):
        if hasMarketplaces(settings) { return true }
        widensLocally = widensLocally || widensPermissions(settings)
      case .none: break
      }
    }
    // Claude's gate: local allow rules ask again only for a file it takes as tracked, at either folder.
    if widensLocally, localFolders.contains(where: { tracking($0) == .tracked }) { return true }
    for directory in GitDirectoryCache.folders(from: folder) where directory != "/" {
      switch object(at: directory, ".mcp.json") {
      case .unreadable: return true
      case .object(let file):
        if let table = file["mcpServers"], mayHaveHeaderHelpers(table) { return true }
      case .none: break
      }
    }
    return false
  }

  /// Claude's check of `folder`'s `.claude/settings.local.json` (2.1.295 `zB`): a link at `.claude` or at
  /// the file, a `.claude/.git`, or an `lstat` that fails other than "no such file" is tracked with no
  /// git run; else `git -C <folder> ls-files --error-unmatch -- ':(icase).claude/settings.local.json'`,
  /// bounded at `timeout`, with no `GIT_*` from this process: 0 tracked, 1 untracked, "not a git
  /// repository" indeterminate, no git untracked, anything else — a timeout included — tracked.
  static func localTracking(
    in folder: String, git: String = "/usr/bin/git", timeout: TimeInterval = gitTimeout
  ) -> LocalTracking {
    for entry in [".claude", ".claude/settings.local.json"] {
      var info = stat()
      if lstat((folder as NSString).appendingPathComponent(entry), &info) == 0 {
        if info.st_mode & S_IFMT == S_IFLNK { return .tracked }
      } else if errno != ENOENT {
        return .tracked
      }
    }
    var info = stat()
    if lstat((folder as NSString).appendingPathComponent(".claude/.git"), &info) == 0 || errno != ENOENT {
      return .tracked
    }
    let spec = BoundedProcessSpec(
      executableURL: URL(fileURLWithPath: git),
      arguments: ["-C", folder, "-c", "core.fsmonitor=false", "ls-files", "--error-unmatch", "--", ":(icase).claude/settings.local.json"],
      environment: ["PATH": "/usr/bin:/bin", "LC_ALL": "C", "GIT_OPTIONAL_LOCKS": "0", "GIT_NO_LAZY_FETCH": "1", "GIT_ALLOW_PROTOCOL": "none"],
      workingDirectory: URL(fileURLWithPath: folder, isDirectory: true), standardInput: Data(), inputEnd: .afterInput,
      timeout: timeout, killGrace: 0.5, stdoutLimit: 16 * 1024, stderrLimit: 4 * 1024)
    let result = BoundedProcess().runBlocking(spec, control: BoundedProcessControl(), hooks: BoundedProcessHooks())
    if result.spawnError == ENOENT { return .untracked }
    guard !result.wasStopped, case .exited(let code)? = result.termination else { return .tracked }
    switch code {
    case 0: return .tracked
    case 1: return .untracked
    case 128 where String(decoding: result.stderr, as: UTF8.self).hasPrefix("fatal: not a git repository"):
      return .indeterminate
    default: return .tracked
    }
  }

  /// Claude's own bound on that git run.
  static let gitTimeout: TimeInterval = 2

  /// Whether an MCP server table may hold a server with a header helper: one has a `headersHelper` key,
  /// or the table is not an object of objects.
  static func mayHaveHeaderHelpers(_ table: Any) -> Bool {
    guard let servers = table as? NSDictionary else { return true }
    for case let (_, server) in servers {
      guard let server = server as? NSDictionary else { return true }
      if server["headersHelper"] != nil { return true }
    }
    return false
  }

  private static func widensPermissions(_ settings: NSDictionary) -> Bool {
    guard let permissions = settings["permissions"] else { return false }
    guard let table = permissions as? NSDictionary else { return true }
    return isNonEmpty(table["allow"]) || isNonEmpty(table["additionalDirectories"])
  }

  private static func hasMarketplaces(_ settings: NSDictionary) -> Bool {
    isNonEmpty(settings["extraKnownMarketplaces"])
  }

  /// Present and not an empty array or object (an odd value counts).
  private static func isNonEmpty(_ value: Any?) -> Bool {
    guard let value, !(value is NSNull) else { return false }
    if let array = value as? NSArray { return array.count > 0 }
    if let table = value as? NSDictionary { return table.count > 0 }
    return true
  }

  private static func unique(_ folders: [String?]) -> [String] {
    var seen = Set<String>()
    return folders.compactMap { $0 }.filter { seen.insert($0).inserted }
  }

  private enum Found {
    case none
    case object(NSDictionary)
    case unreadable
  }

  private static func object(at folder: String, _ file: String) -> Found {
    switch ClaudeProjectTrust.readFile((folder as NSString).appendingPathComponent(file)) {
    case .missing: return .none
    case .unreadable: return .unreadable
    case .data(let data):
      guard JSONDuplicateKeys.hasDuplicate(data) == false,
        let object = try? JSONSerialization.jsonObject(with: data) as? NSDictionary
      else { return .unreadable }
      return .object(object)
    }
  }
}
