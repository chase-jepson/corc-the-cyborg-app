import Foundation

public enum AccountMatrixGuardViolation: Error, Equatable, Sendable {
  case notAbsolutePath
  case insideRepository
  case dailyDriverHome
  case outsideProofHomeRoot
  case invalidJSON
  case missingHomePath
}

/// One account-matrix entry: an opaque local label plus the account-home directory the harness will
/// point the provider CLI at (via `CLAUDE_CONFIG_DIR` / `CODEX_HOME`). No credentials, no account
/// identifiers — only a label and a path.
public struct AccountMatrixEntry: Codable, Sendable, Equatable {
  public let label: String
  public let home: String

  public init(label: String, home: String) {
    self.label = label
    self.home = home
  }
}

/// Refuses any account-home path that is unsafe to point a live provider CLI at (spec line 388). Two
/// refusal classes: (a) a path INSIDE the repository, and (b) a DAILY-DRIVER home — `~/.claude`,
/// `~/.claude-work`, the default `~/.codex`, or any path outside the single declared proof-home root.
/// The real `account-matrix.json` lives outside the repo and is gitignored; only the synthetic
/// `account-matrix.example.json` (fictional paths) is committed.
public struct AccountMatrixGuard: Sendable {
  private let repositoryRoot: String
  private let proofHomeRoot: String
  private let dailyDriverHomes: [String]

  /// - Parameters:
  ///   - repositoryRoot: absolute path to the repository root (refusal class a).
  ///   - proofHomeRoot: the single declared proof-home root (scratch, outside the repo); every entry
  ///     must live under it.
  ///   - dailyDriverHomes: the untouchable daily-driver homes, supplied at runtime (never committed).
  public init(repositoryRoot: String, proofHomeRoot: String, dailyDriverHomes: [String]) {
    self.repositoryRoot = Self.normalize(repositoryRoot)
    self.proofHomeRoot = Self.normalize(proofHomeRoot)
    self.dailyDriverHomes = dailyDriverHomes.map(Self.normalize)
  }

  public func validate(accountHomePath: String) throws {
    guard accountHomePath.hasPrefix("/") else {
      throw AccountMatrixGuardViolation.notAbsolutePath
    }
    let path = Self.normalize(accountHomePath)

    // Refusal class (a): inside the repository.
    if Self.isAtOrUnder(path, root: repositoryRoot) {
      throw AccountMatrixGuardViolation.insideRepository
    }
    // Refusal class (b): a daily-driver home (exact match or a subpath of one). Case-insensitive
    // because APFS is case-insensitive by default (`.CLAUDE` must not slip past `.claude`).
    for home in dailyDriverHomes where Self.isAtOrUnder(path, root: home, caseInsensitive: true) {
      throw AccountMatrixGuardViolation.dailyDriverHome
    }
    // Refusal class (b): anything outside the single declared proof-home root.
    guard Self.isAtOrUnder(path, root: proofHomeRoot) else {
      throw AccountMatrixGuardViolation.outsideProofHomeRoot
    }
  }

  public func validate(matrixData: Data) throws {
    let entries: [AccountMatrixEntry]
    do {
      entries = try JSONDecoder().decode([AccountMatrixEntry].self, from: matrixData)
    } catch {
      throw AccountMatrixGuardViolation.invalidJSON
    }
    for entry in entries {
      guard !entry.home.isEmpty else {
        throw AccountMatrixGuardViolation.missingHomePath
      }
      try validate(accountHomePath: entry.home)
    }
  }

  /// True when `path` equals `root` or is a descendant of it — with a path-component boundary so
  /// `/a/foo-bar` is never treated as under `/a/foo`.
  private static func isAtOrUnder(_ path: String, root: String, caseInsensitive: Bool = false) -> Bool {
    if root.isEmpty { return false }
    let p = caseInsensitive ? path.lowercased() : path
    let r = caseInsensitive ? root.lowercased() : root
    return p == r || p.hasPrefix(r + "/")
  }

  /// Canonicalizes a path: collapses `.`/`..` AND resolves symbolic-link components that exist on
  /// disk (via `resolvingSymlinksInPath`), so a proof-home entry that is a symlink to a daily-driver
  /// home is caught by both refusal classes rather than slipping past on its surface path.
  private static func normalize(_ path: String) -> String {
    ((path as NSString).standardizingPath as NSString).resolvingSymlinksInPath
  }
}
