import Darwin
import Foundation

/// PP9 D3, defense in depth next to the pinned skills keys. Codex's own process, outside Seatbelt,
/// loads every skill under `.codex/` and `.agents/` from its working folder up to the copy's root,
/// and follows a linked skill folder out of the copy (`docs/evidence/codex-audit-fence/d3-skills-check.json`).
/// A `$name` mention then pulls that outside `SKILL.md` into the request whole.
///
/// So before a Codex audit starts, every link under a `.codex` or `.agents` folder anywhere in the
/// copy must resolve inside the copy. A folder such a link points to in the copy is checked the same
/// way. A link that leaves the copy, or points nowhere, refuses the run; so does a folder the check
/// cannot read. Links elsewhere in the copy are out of scope: Seatbelt resolves them for every tool
/// command.
///
/// Those folders are found the way Codex finds them: by asking the disk for `<folder>/.codex` and
/// `<folder>/.agents` in every folder of the copy. The Mac's disk answers for other spellings too
/// (any letter case, and `ſ`, U+017F, for `s`), and Codex loads skills from them (review MED-1), so
/// no list of names is trusted.
enum CodexSkillLinks {
  /// The names Codex opens skills folders by.
  static let folderNames = [".codex", ".agents"]

  /// Why the copy cannot start a Codex audit, or nil. `copy` is spelled as `realpath` gives it.
  static func problem(copy: String) -> AuditCommandError? {
    var trees = skillFolders(in: copy)
    if let unreadable = walk(copy, copy: copy, visit: { path, kind in
      if kind == .folder { trees += skillFolders(in: path) }
      return .descend
    }) {
      return .skillLinksUnchecked(unreadable)
    }
    return check(trees, copy: copy)
  }

  /// What the disk finds at `<folder>/.codex` and `<folder>/.agents`: a folder or a link.
  private static func skillFolders(in folder: String) -> [String] {
    folderNames.map { folder + "/" + $0 }.filter { kind(of: $0) != .other }
  }

  /// Checks each tree: a link must stay in the copy, and a folder it points to is checked too.
  private static func check(_ trees: [String], copy: String) -> AuditCommandError? {
    var queue = trees
    var walked = Set<String>()
    var found: AuditCommandError?
    func follow(_ link: String) -> Bool {
      guard let target = AuditCommandBuilder.realPath(link), target == copy || target.hasPrefix(copy + "/") else {
        found = .skillLinkLeavesCopy(relative(onDisk(link), in: copy))
        return false
      }
      if isFolder(target) { queue.append(target) }
      return true
    }
    while let next = queue.popLast() {
      if kind(of: next) == .link {
        guard follow(next) else { return found }
        continue
      }
      guard walked.insert(next).inserted else { continue }
      if let unreadable = walk(next, copy: copy, visit: { path, kind in
        guard kind == .link else { return .descend }
        return follow(path) ? .descend : .stop
      }) {
        return .skillLinksUnchecked(unreadable)
      }
      if let found { return found }
    }
    return nil
  }

  enum Step { case descend, skip, stop }
  enum Kind { case link, folder, other }

  /// Visits every entry under `folder` without following a link (a link is visited, never entered).
  /// The copy's own `.git` is skipped. Returns the first entry it could not read, relative to `copy`.
  /// Only a folder's descendants are ever skipped: `skipDescendants` on a file skips the NEXT
  /// folder's instead, which would hide whatever is in it.
  private static func walk(_ folder: String, copy: String, visit: (String, Kind) -> Step) -> String? {
    var unreadable: String?
    guard
      let entries = FileManager.default.enumerator(
        at: URL(fileURLWithPath: folder, isDirectory: true), includingPropertiesForKeys: nil, options: [],
        errorHandler: { url, _ in
          unreadable = relative(url.path, in: copy)
          return false
        })
    else { return relative(folder, in: copy) }
    for case let url as URL in entries {
      let path = url.path
      let kind = kind(of: path)
      let step = path == copy + "/.git" ? .skip : visit(path, kind)
      switch step {
      case .descend: break
      case .skip: if kind == .folder { entries.skipDescendants() }
      case .stop: return nil
      }
    }
    return unreadable
  }

  /// What the entry itself is (a link is not followed).
  private static func kind(of path: String) -> Kind {
    var info = stat()
    guard lstat(path, &info) == 0 else { return .other }
    switch info.st_mode & S_IFMT {
    case S_IFLNK: return .link
    case S_IFDIR: return .folder
    default: return .other
    }
  }

  private static func isFolder(_ path: String) -> Bool {
    var info = stat()
    return stat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
  }

  /// `path` as the disk spells it (`.agentſ`, not the `.agents` it was found by): its folder through
  /// `realpath`, its own name from the folder's listing (the entry that is the same file).
  private static func onDisk(_ path: String) -> String {
    let folder = (path as NSString).deletingLastPathComponent
    let real = AuditCommandBuilder.realPath(folder) ?? folder
    var name = (path as NSString).lastPathComponent
    var info = stat()
    if lstat(path, &info) == 0, let entries = try? FileManager.default.contentsOfDirectory(atPath: real) {
      name = entries.first { entry in
        var other = stat()
        return lstat(real + "/" + entry, &other) == 0 && other.st_ino == info.st_ino && other.st_dev == info.st_dev
      } ?? name
    }
    return real + "/" + name
  }

  private static func relative(_ path: String, in copy: String) -> String {
    path.hasPrefix(copy + "/") ? String(path.dropFirst(copy.count + 1)) : path
  }
}
