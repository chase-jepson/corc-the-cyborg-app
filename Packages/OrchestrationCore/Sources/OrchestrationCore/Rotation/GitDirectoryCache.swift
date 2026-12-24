import Darwin
import Foundation

/// Each watched folder's git directory, for the index-lock check (A22, review-f3 B4). A found directory is
/// kept for the run, as before. A folder that is not in a repository at all — no `.git` in it or in any
/// folder above it — is known as such for `notRepositoryLifetime`, so its pane no longer runs
/// `git rev-parse` every second; after that it is looked at again, so a `git init` there is seen. A git
/// run that fails in a folder with a `.git` above it is never kept: the next tick runs it again, and the
/// index lock is never skipped for longer than one tick because git was slow once.
public struct GitDirectoryCache: Sendable, Equatable {
  /// How long "not in a repository" is believed.
  public static let notRepositoryLifetime: TimeInterval = 30

  /// What one look found.
  public enum Found: Sendable, Equatable {
    case directory(URL)
    /// No `.git` in the folder or above it.
    case notRepository
    /// A `.git` is there, but git gave no directory (it failed, timed out or refused): look again.
    case unknown

    public var directory: URL? {
      if case .directory(let url) = self { return url }
      return nil
    }
  }

  private var directories: [String: URL] = [:]
  private var notRepositorySince: [String: Date] = [:]

  public init() {}

  /// What is known of `folder` at `now`; nil when it must be looked at. A clock set back forgets the
  /// "not in a repository" answer.
  public func known(_ folder: String, now: Date) -> Found? {
    if let directory = directories[folder] { return .directory(directory) }
    guard let since = notRepositorySince[folder], now >= since,
      now.timeIntervalSince(since) < Self.notRepositoryLifetime
    else { return nil }
    return .notRepository
  }

  /// Keeps what a look at `folder` found at `now`; `.unknown` is not kept.
  public mutating func record(_ found: Found, of folder: String, at now: Date) {
    switch found {
    case .directory(let url):
      directories[folder] = url
      notRepositorySince[folder] = nil
    case .notRepository:
      notRepositorySince[folder] = now
    case .unknown:
      notRepositorySince[folder] = nil
    }
  }

  /// Drops every folder not in `folders`: only the watched panes' folders are kept.
  public mutating func keep(only folders: Set<String>) {
    directories = directories.filter { folders.contains($0.key) }
    notRepositorySince = notRepositorySince.filter { folders.contains($0.key) }
  }

  /// Looks at `folder` now: no `.git` in it or above its REAL path — git walks the real parents, so a
  /// link from outside into a repository is in it (review-f3b MF-1) — is `.notRepository` without
  /// running git; else `gitDirectory` (git itself) decides. Blocking: never on the main actor.
  public static func look(
    _ folder: String, hasGitEntry: (String) -> Bool = hasGitEntry(in:),
    gitDirectory: (String) -> URL? = { ProtectedOperationScan.gitDirectory(of: $0) }
  ) -> Found {
    guard folders(from: CodexProjectTrust.realPath(folder) ?? folder).contains(where: hasGitEntry) else {
      return .notRepository
    }
    return gitDirectory(folder).map(Found.directory) ?? .unknown
  }

  /// `folder` and every folder above it, up to `/`.
  static func folders(from folder: String) -> [String] {
    var path = URL(fileURLWithPath: folder, isDirectory: true).standardizedFileURL.path
    var found = [path]
    while path != "/", !path.isEmpty {
      path = (path as NSString).deletingLastPathComponent
      found.append(path.isEmpty ? "/" : path)
    }
    return found
  }

  /// Whether `folder` holds a `.git` entry of any kind (a folder, a worktree's file, a link): git would
  /// look there, so only git can say.
  public static func hasGitEntry(in folder: String) -> Bool {
    var info = stat()
    return lstat((folder as NSString).appendingPathComponent(".git"), &info) == 0
  }
}
