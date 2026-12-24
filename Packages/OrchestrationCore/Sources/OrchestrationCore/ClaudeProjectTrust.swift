import Darwin
import Foundation
import SessionAllocation

/// Whether an account's Claude trusts a folder, read only from the account's own config file (CT-78,
/// review-f3 B2). A Claude in a folder it does not trust stops at its trust dialog, where Enter is "No,
/// exit" (C0): a hidden successor there would wait unseen and roll back after 5 minutes.
///
/// Claude 2.1.295's rule, read from its code and checked with live no-turn launches (2026-10-08):
/// - The file: `.config.json` in the account's config folder when it is there (an old name), else
///   `.claude.json` — in `CLAUDE_CONFIG_DIR` for an account launched with it, in the home folder for the
///   default account, which launches without it.
/// - The key: `projects["<folder>"].hasTrustDialogAccepted`. Folders are real paths in NFC, compared byte
///   for byte.
/// - The folders that count: the project's own key — a repository's top folder (for a linked worktree,
///   the top folder of the repository it belongs to), or the folder itself outside a repository — and
///   every folder from the launch folder up to the repository's top, or up to `/` outside a repository. A
///   folder above the repository's top does not count: live, a repository inside a trusted folder showed
///   the dialog.
/// - Trust from a folder above only: Claude asks again when the folder's own settings widen what it may
///   do (`ClaudeProjectSettings`). Live, Claude's own "don't ask again" rules in a folder's untracked
///   `settings.local.json` brought no dialog.
/// - Accepting the dialog saves the project's own key, so "Open this folder once with <account> first."
///   is what makes this check pass.
///
/// Only `projects`, each project's `hasTrustDialogAccepted` and its local MCP servers' header helpers
/// are looked at; no other key is read or kept. Only `true` counts. Anything this reader can't read for
/// sure — no config folder, a file too large or not a JSON object, a key written twice (review-f3b
/// SHOULD-3: Foundation keeps one, Claude's JSON.parse the last) — is refused with its own reason, never
/// sent into a dialog nobody sees (fail closed).
public enum ClaudeProjectTrust {
  public enum Verdict: Sendable, Equatable {
    case trusted
    /// The account never trusted the folder.
    case notTrusted
    /// Trusted from a folder above only, but the folder's own settings make Claude ask again.
    case asksAgain
    /// The account's config can't be read for sure.
    case unreadable
  }

  /// What a refused Claude successor or Rotate To says; nil when it may start.
  public static func refusal(_ verdict: Verdict, account: String) -> String? {
    switch verdict {
    case .trusted: nil
    case .notTrusted: notTrustedReason(account: account)
    case .asksAgain: "This folder has its own Claude settings, so \(account) asks about it again. Open it once with \(account) and trust it there first."
    case .unreadable: "Corc couldn't read \(account)'s Claude settings to check that it trusts this folder."
    }
  }

  public static func notTrustedReason(account: String) -> String {
    "Open this folder once with \(account) first."
  }

  /// The config file Claude reads for `subscription`'s account, launched as `AgentLaunchResolver`
  /// launches it; nil when the account has no config folder here.
  public static func configFile(
    for subscription: Subscription, toolchain: AgentToolchain, home: String, exists: (String) -> Bool = fileExists
  ) -> String? {
    guard subscription.provider == .claude, let configDir = toolchain.claudeConfigDirByWorkspace[subscription.workspace]
    else { return nil }
    let legacy = (configDir as NSString).appendingPathComponent(".config.json")
    if exists(legacy) { return legacy }
    let isDefaultHome = toolchain.claudeDefaultConfigDir.map { AgentLaunchResolver.isSameFolder($0, configDir) } ?? false
    return ((isDefaultHome ? home : configDir) as NSString).appendingPathComponent(".claude.json")
  }

  /// Whether the Claude whose config file is `configFile` (nil: no config folder) starts in `folder`
  /// without its trust dialog.
  public static func verdict(folder: String, configFile: String?, read: (String) -> FileRead = readFile) -> Verdict {
    guard let configFile else { return .unreadable }
    guard let real = CodexProjectTrust.realPath(folder).map(nfc) else { return .notTrusted }
    let data: Data
    switch read(configFile) {
    case .missing: return .notTrusted
    case .unreadable: return .unreadable
    case .data(let bytes): data = bytes
    }
    guard JSONDuplicateKeys.hasDuplicate(data) == false, let table = projects(inConfig: data) else { return .unreadable }
    let candidates = candidates(for: real)
    guard let key = candidates.first else { return .notTrusted }
    if table.trusted.contains(where: { same($0, key) }) { return .trusted }
    guard candidates.dropFirst().contains(where: { path in table.trusted.contains { same($0, path) } }) else {
      return .notTrusted
    }
    let top = repositoryTop(of: real)
    let hasHeaderHelper = table.withHeaderHelperServers.contains { same($0, key) }
    let asksAgain = hasHeaderHelper || ClaudeProjectSettings.asksAgain(folder: real, top: top, mainTop: top.map { _ in key })
    return asksAgain ? .asksAgain : .trusted
  }

  /// Whether the verdict for `folder` is `.trusted`.
  public static func isTrusted(folder: String, configFile: String?, read: (String) -> FileRead = readFile) -> Bool {
    verdict(folder: folder, configFile: configFile, read: read) == .trusted
  }

  static func same(_ a: String, _ b: String) -> Bool { a.utf8.elementsEqual(b.utf8) }

  /// The folders whose trust lets Claude start in `folder` (a real path in NFC) without its dialog: the
  /// project's own key first, then the folder and those above it up to the repository's top (or `/`).
  static func candidates(for folder: String) -> [String] {
    let top = repositoryTop(of: folder)
    var walk: [String] = []
    var current = folder
    while true {
      walk.append(current)
      if current == top { break }
      let parent = (current as NSString).deletingLastPathComponent
      if parent == current || parent.isEmpty { break }
      current = parent
    }
    let key = top.map(projectKey(ofTop:)) ?? folder
    return [key] + walk.filter { $0 != key }
  }

  /// The nearest folder at or above `folder` that holds a `.git` folder or file (a link to one counts);
  /// nil outside a repository.
  static func repositoryTop(of folder: String) -> String? {
    var current = folder
    while true {
      if isFolderOrFile((current as NSString).appendingPathComponent(".git")) { return current }
      let parent = (current as NSString).deletingLastPathComponent
      if parent == current || parent.isEmpty { return nil }
      current = parent
    }
  }

  /// A repository top's project key: for a linked worktree whose `.git` file names a worktree folder that
  /// points back at it, the top folder of its main repository; for anything else, `top` itself.
  static func projectKey(ofTop top: String) -> String {
    guard let text = smallText((top as NSString).appendingPathComponent(".git")),
      text.hasPrefix("gitdir:")
    else { return top }
    let worktreeGitDir = resolved(String(text.dropFirst("gitdir:".count)).trimmingCharacters(in: .whitespaces), from: top)
    guard let common = smallText((worktreeGitDir as NSString).appendingPathComponent("commondir")),
      let back = smallText((worktreeGitDir as NSString).appendingPathComponent("gitdir"))
    else { return top }
    let commonDir = resolved(common, from: worktreeGitDir)
    guard (worktreeGitDir as NSString).deletingLastPathComponent == (commonDir as NSString).appendingPathComponent("worktrees"),
      let pointsAt = CodexProjectTrust.realPath(resolved(back, from: worktreeGitDir)),
      let topReal = CodexProjectTrust.realPath(top),
      pointsAt == (topReal as NSString).appendingPathComponent(".git")
    else { return top }
    guard (commonDir as NSString).lastPathComponent == ".git" else {
      return isFolderOrFile((commonDir as NSString).appendingPathComponent(".git")) ? top : nfc(commonDir)
    }
    return nfc((commonDir as NSString).deletingLastPathComponent)
  }

  /// What the projects table says, by project path.
  struct ProjectsTable: Equatable {
    /// Whose `hasTrustDialogAccepted` is JSON `true`.
    var trusted: [String] = []
    /// Whose local MCP servers may have header helpers: one has a `headersHelper` key, or the server table
    /// is not one this reader can follow.
    var withHeaderHelperServers: [String] = []
  }

  /// The projects table; nil when `data` is not a JSON object. It is read as `NSDictionary`, so two keys
  /// that differ only in Unicode normalization stay two keys.
  static func projects(inConfig data: Data) -> ProjectsTable? {
    guard let root = try? JSONSerialization.jsonObject(with: data) as? NSDictionary else { return nil }
    var table = ProjectsTable()
    guard let projects = root["projects"] as? NSDictionary else { return table }
    for case let (key as NSString, value as NSDictionary) in projects {
      if let accepted = value["hasTrustDialogAccepted"] as? NSNumber, CFGetTypeID(accepted) == CFBooleanGetTypeID(),
        accepted.boolValue
      {
        table.trusted.append(key as String)
      }
      if let servers = value["mcpServers"], ClaudeProjectSettings.mayHaveHeaderHelpers(servers) {
        table.withHeaderHelperServers.append(key as String)
      }
    }
    return table
  }

  /// `path` made absolute against `base` and its `.` and `..` steps folded, without following links.
  static func resolved(_ path: String, from base: String) -> String {
    let full = path.hasPrefix("/") ? path : (base as NSString).appendingPathComponent(path)
    var parts: [Substring] = []
    for part in full.split(separator: "/", omittingEmptySubsequences: true) {
      if part == "." { continue }
      if part == ".." {
        _ = parts.popLast()
      } else {
        parts.append(part)
      }
    }
    return "/" + parts.joined(separator: "/")
  }

  static func nfc(_ path: String) -> String { path.precomposedStringWithCanonicalMapping }

  private static func isFolderOrFile(_ path: String) -> Bool {
    var info = stat()
    guard stat(path, &info) == 0 else { return false }
    let kind = info.st_mode & S_IFMT
    return kind == S_IFDIR || kind == S_IFREG
  }

  /// A small regular file's text, trimmed; nil for anything else.
  private static func smallText(_ path: String) -> String? {
    var info = stat()
    guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= 4096,
      let data = FileManager.default.contents(atPath: path), let text = String(data: data, encoding: .utf8)
    else { return nil }
    return text.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  public static func fileExists(_ path: String) -> Bool {
    FileManager.default.fileExists(atPath: path)
  }

  /// What reading a file found.
  public enum FileRead: Sendable, Equatable {
    case missing
    case data(Data)
    /// There, but not a regular file, too large, or not readable.
    case unreadable
  }

  /// A file's bytes when it is a regular file (a link to one counts: dotfile managers link the config);
  /// opened without blocking, so a FIFO in its place never stalls the caller.
  public static func readFile(_ path: String) -> FileRead {
    let descriptor = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
    guard descriptor >= 0 else { return errno == ENOENT ? .missing : .unreadable }
    defer { close(descriptor) }
    var info = stat()
    guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= byteLimit else {
      return .unreadable
    }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    while true {
      let count = read(descriptor, &buffer, buffer.count)
      if count < 0, errno == EINTR { continue }
      guard count >= 0 else { return .unreadable }
      guard count > 0 else { return .data(data) }
      data.append(contentsOf: buffer[..<count])
      guard data.count <= byteLimit else { return .unreadable }
    }
  }

  /// A larger file is not read at all (`.unreadable`).
  public static let byteLimit = 64 << 20
}
