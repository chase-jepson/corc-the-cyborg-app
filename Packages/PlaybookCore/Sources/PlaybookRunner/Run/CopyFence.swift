import CryptoKit
import Darwin
import Foundation
import GitPanelCore
import WorktreeCore

/// What git says about a run's copy at one moment (plan §3.3 steps 6 and 10). Read with the
/// ignored-aware status and `ls-files -v`, so ignored files and skip-worktree / assume-unchanged tags
/// count — edits behind those tags never show in a plain status, yet removing the copy deletes them.
public struct CopySnapshot: Codable, Equatable, Sendable {
  /// The commit HEAD names; nil when git could not say.
  public let head: String?
  /// The branch HEAD is on; nil when detached.
  public let headBranch: String?
  /// The copy's branch tip in the repository; nil when the branch is gone.
  public let branchTip: String?
  /// The status entries (porcelain v2, without `#` headers): changed, untracked and ignored files.
  public let changes: [String]
  /// SHA-256 of `git ls-files -v -z`: every tracked file with its tag.
  public let tagsDigest: String
  /// What `git status` cannot see but `worktree remove` deletes: every empty folder, and every entry
  /// inside a submodule's folder (`ls-files -s` mode 160000), by relative path. Sorted.
  public let untracked: [String]

  public init(
    head: String?, headBranch: String?, branchTip: String?, changes: [String], tagsDigest: String,
    untracked: [String] = []
  ) {
    self.head = head
    self.headBranch = headBranch
    self.branchTip = branchTip
    self.changes = changes
    self.tagsDigest = tagsDigest
    self.untracked = untracked
  }

  private enum CodingKeys: String, CodingKey {
    case head, headBranch, branchTip, changes, tagsDigest, untracked
  }

  /// Reads a snapshot saved before `untracked` existed as having none.
  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      head: try container.decodeIfPresent(String.self, forKey: .head),
      headBranch: try container.decodeIfPresent(String.self, forKey: .headBranch),
      branchTip: try container.decodeIfPresent(String.self, forKey: .branchTip),
      changes: try container.decode([String].self, forKey: .changes),
      tagsDigest: try container.decode(String.self, forKey: .tagsDigest),
      untracked: try container.decodeIfPresent([String].self, forKey: .untracked) ?? [])
  }

  static func digest(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }

  /// Porcelain v2 `-z` entries, without headers. A rename entry's second path is its own field; it is
  /// kept as an entry too, which only matters for showing it.
  static func changes(fromStatus data: Data) -> [String] {
    String(decoding: data, as: UTF8.self).split(separator: "\0").map(String.init).filter { !$0.hasPrefix("#") }
  }
}

/// The fence check (plan §3.5, §3.3 steps 6 and 10): it detects any change inside the copy — tracked,
/// untracked, ignored, index tags — and a moved HEAD or branch. Honest limit: the copy shares the
/// main repository's `.git` (objects, refs, config, hooks); a write there is not seen.
public enum CopyFence {
  static let shownChanges = 5

  /// Step 6: a copy right after `git worktree add` must hold nothing but its checkout, at its base on
  /// its branch. A post-checkout hook that left files fails the run ("copy not clean after create").
  public static func baselineProblems(_ snapshot: CopySnapshot, copy: CreatedWorktree) -> [String] {
    positionProblems(snapshot, copy: copy) + changeProblems(snapshot)
  }

  /// Step 10: anything that differs from the baseline, or from where the copy was made.
  public static func problems(baseline: CopySnapshot, after: CopySnapshot, copy: CreatedWorktree) -> [String] {
    var problems = positionProblems(after, copy: copy) + changeProblems(after)
    if after.tagsDigest != baseline.tagsDigest {
      problems.append("A tracked file's index tag changed (skip-worktree or assume-unchanged).")
    }
    if after.untracked != baseline.untracked {
      let changed = Set(after.untracked).symmetricDifference(baseline.untracked).sorted()
      let shown = changed.prefix(shownChanges).map { PlainTextLine.cleaned($0) }.joined(separator: "; ")
      let more = changed.count > shownChanges ? " and \(changed.count - shownChanges) more" : ""
      problems.append("Folders git does not track changed: \(shown)\(more).")
    }
    return problems
  }

  private static func positionProblems(_ snapshot: CopySnapshot, copy: CreatedWorktree) -> [String] {
    var problems: [String] = []
    if snapshot.head != copy.baseCommit { problems.append("The copy's HEAD moved off \(copy.baseCommit.prefix(12)).") }
    if snapshot.headBranch != copy.branch { problems.append("The copy is no longer on \(copy.branch).") }
    if snapshot.branchTip != copy.baseCommit { problems.append("The branch \(copy.branch) moved.") }
    return problems
  }

  private static func changeProblems(_ snapshot: CopySnapshot) -> [String] {
    guard !snapshot.changes.isEmpty else { return [] }
    let shown = snapshot.changes.prefix(shownChanges).map { PlainTextLine.cleaned($0) }.joined(separator: "; ")
    let more = snapshot.changes.count > shownChanges ? " and \(snapshot.changes.count - shownChanges) more" : ""
    return ["Files in the copy changed: \(shown)\(more)."]
  }

  /// Reads a snapshot with real git: HEAD and its branch in the copy, the branch tip in the
  /// repository, the ignored-aware status and the index tags.
  public static func inspect(_ copy: CreatedWorktree, git: any GitCommandRunning) async throws -> CopySnapshot {
    let folder = URL(fileURLWithPath: copy.path)
    let repository = URL(fileURLWithPath: copy.repositoryToplevel)
    let status = try await git.run(GitCommand.ignoredAwareStatus(), in: folder).standardOutput
    let tags = try await git.run(GitCommand.trackedFilesWithTags(), in: folder).standardOutput
    let modes = try await git.run(GitCommand.trackedFilesWithModes(), in: folder).standardOutput
    return CopySnapshot(
      head: await line(GitCommand.verifyCommit("HEAD"), in: folder, git: git),
      headBranch: await line(GitCommand.currentBranchName(), in: folder, git: git),
      branchTip: await line(GitCommand.verifyCommit("refs/heads/" + copy.branch), in: repository, git: git),
      changes: CopySnapshot.changes(fromStatus: status),
      tagsDigest: CopySnapshot.digest(tags),
      untracked: try untrackedEntries(in: folder, gitlinks: gitlinks(fromModes: modes)))
  }

  /// Paths of `ls-files -s -z` entries with mode 160000 (submodules).
  static func gitlinks(fromModes data: Data) -> Set<String> {
    Set(String(decoding: data, as: UTF8.self).split(separator: "\0").compactMap { entry -> String? in
      guard entry.hasPrefix("160000 "), let tab = entry.firstIndex(of: "\t") else { return nil }
      return String(entry[entry.index(after: tab)...])
    })
  }

  /// More entries than this in the copy stops the walk; the snapshot then says so (and differs
  /// from a baseline that did not stop at the same place).
  static let walkLimit = 200_000

  /// Every empty folder of the copy, and every entry inside a submodule folder (`sub:` + path),
  /// sorted. Links are not followed. The copy's own `.git` file is skipped.
  static func untrackedEntries(in folder: URL, gitlinks: Set<String>) throws -> [String] {
    guard let walker = FileManager.default.enumerator(atPath: folder.path) else { throw CocoaError(.fileReadUnknown) }
    var folders: [String] = []
    var parents = Set<String>()
    var inside: [String] = []
    var count = 0
    while let relative = walker.nextObject() as? String {
      if relative == ".git" {
        walker.skipDescendants()
        continue
      }
      count += 1
      guard count <= walkLimit else {
        return (inside + folders.map { "empty:" + $0 }).sorted() + ["<more than \(walkLimit) entries>"]
      }
      parents.insert((relative as NSString).deletingLastPathComponent)
      if let link = gitlinks.first(where: { relative.hasPrefix($0 + "/") }) { inside.append("sub:\(link): \(relative)") }
      var info = stat()
      if lstat(folder.appendingPathComponent(relative).path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR {
        folders.append(relative)
      }
    }
    let empty = folders.filter { !parents.contains($0) }.map { "empty:" + $0 }
    return (inside + empty).sorted()
  }

  /// The first output line, or nil when git failed or printed nothing.
  private static func line(_ arguments: [String], in folder: URL, git: any GitCommandRunning) async -> String? {
    guard let result = try? await git.run(arguments, in: folder) else { return nil }
    let text = String(decoding: result.standardOutput, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    return text.isEmpty ? nil : text
  }
}

/// Agent- or repository-made text shown back in a record: one line, no format characters, capped.
enum PlainTextLine {
  static let limit = 300

  static func cleaned(_ text: String) -> String {
    let kept = text.unicodeScalars.filter { scalar in
      switch scalar.properties.generalCategory {
      case .control, .lineSeparator, .paragraphSeparator, .format: false
      default: true
      }
    }
    return String(String.UnicodeScalarView(kept.prefix(limit)))
  }
}
