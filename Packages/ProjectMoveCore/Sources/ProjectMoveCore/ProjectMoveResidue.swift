import Darwin
import Foundation
import PlaybookCore
import PlaybookRunner
import SessionPaneCore

/// What the re-key left behind (plan §4.12, B3). It looks for the old PATHS, matched ignoring case (a
/// canonical path may come back in either spelling, and stored strings hold both), and for the old KEYS.
/// A hit in a keyed value, a folder still named by an old key, the held-runs index, or the App's defaults
/// export fails the run. Old paths in history (handoffs, replies, journals, logs, reports) are counted.
public struct ProjectMoveResidueReport: Codable, Equatable, Sendable {
  public struct History: Codable, Equatable, Sendable {
    /// The data folder's top folder (`agents`, `messages`, `playbooks`, …) or `files` for its own files.
    public let place: String
    public let files: Int
    public let hits: Int
  }

  /// Each a plain line; any one fails the run.
  public let problems: [String]
  public let history: [History]

  public var isClean: Bool { problems.isEmpty }
}

public enum ProjectMoveResidue {
  /// Files larger than this are not read for the history count (and are counted as skipped).
  static let historyFileLimit = 64 * 1_024 * 1_024

  public static func scan(
    _ sources: ProjectMoveSources, move: ProjectMove, oldKeys: [ProjectMoveOldKey], defaultsExport: String? = nil
  ) -> ProjectMoveResidueReport {
    let finder = ResidueText(move: move, oldKeys: oldKeys)
    var problems = keyedValueProblems(sources, finder)
    for oldKey in oldKeys {
      let folder = sources.folder(of: oldKey.kind).appendingPathComponent(oldKey.key)
      if ProjectMoveFiles.exists(folder) { problems.append("\(oldKey.kind.folderName)/\(oldKey.key) is still there.") }
    }
    if let index = try? StoredProjectState.contents(of: sources.playbooks.heldRunsFile), finder.hits(in: index) > 0 {
      problems.append("playbooks/\(PlaybookDataFolder.heldRunsFileName) still names an old path or key.")
    }
    if let defaultsExport, finder.hits(in: Data(defaultsExport.utf8)) > 0 {
      problems.append("The settings of Corc the Cyborg still name an old path or key.")
    }
    return ProjectMoveResidueReport(problems: problems, history: history(sources, finder))
  }

  /// Every keyed value, read through its owner, still in an old folder (ignoring case).
  static func keyedValueProblems(_ sources: ProjectMoveSources, _ finder: ResidueText) -> [String] {
    var problems: [String] = []
    switch Result(catching: { try AgentSessionDescriptorStore(fileURL: sources.sessionsFile).load() }) {
    case .failure(let error): problems.append("The saved sessions can't be checked: \(error).")
    case .success(let descriptors):
      for descriptor in descriptors {
        let paths = [descriptor.project.url.path, descriptor.worktree?.path, descriptor.worktree?.launchDirectory,
          descriptor.worktree?.repositoryToplevel].compactMap { $0 }
        if paths.contains(where: finder.isOldPath) {
          problems.append("A saved session still names an old folder (\(descriptor.id.uuidString)).")
        }
      }
    }
    switch PlaybookStateStore(folder: sources.playbooks).read() {
    case .unreadable(let reason): problems.append("The Playbooks state can't be checked: \(reason)")
    case .readable(let states):
      for entry in states.entries where finder.isOldPath(entry.key.repository) {
        problems.append("A playbook record still names an old folder (\(entry.key.id)).")
      }
    }
    let listing = PlaybookRunStore(folder: sources.playbooks).allRuns()
    if !listing.unlisted.isEmpty { problems.append("A folder of run records can't be listed.") }
    for record in listing.records {
      let worktree = record.copy?.worktree
      let paths = [record.playbook.repository, record.projectFolder, worktree?.path, worktree?.launchDirectory,
        worktree?.repositoryToplevel].compactMap { $0 }
      if paths.contains(where: finder.isOldPath) {
        problems.append("A run record still names an old folder (\(record.runID)).")
      }
    }
    return problems
  }

  /// Old paths and keys in every other file of the data folder, by top folder. Its own records, the
  /// backups and links are not read.
  static func history(_ sources: ProjectMoveSources, _ finder: ResidueText) -> [ProjectMoveResidueReport.History] {
    var counts: [String: (files: Int, hits: Int)] = [:]
    let root = sources.dataFolder.path
    guard let walker = FileManager.default.enumerator(atPath: root) else { return [] }
    while let relative = walker.nextObject() as? String {
      let parts = relative.split(separator: "/")
      if parts.first.map(String.init) == ProjectMoveRecord.folderName {
        walker.skipDescendants()
        continue
      }
      let path = root + "/" + relative
      var info = stat()
      guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
        !relative.contains(ProjectMoveFiles.backupInfix)
      else { continue }
      let place = parts.count > 1 ? String(parts[0]) : "files"
      guard Int(info.st_size) <= historyFileLimit, let data = FileManager.default.contents(atPath: path) else {
        counts["skipped", default: (0, 0)].files += 1
        continue
      }
      let hits = finder.hits(in: data)
      guard hits > 0 else { continue }
      counts[place, default: (0, 0)].files += 1
      counts[place, default: (0, 0)].hits += hits
    }
    return counts.keys.sorted().map { ProjectMoveResidueReport.History(place: $0, files: counts[$0]!.files, hits: counts[$0]!.hits) }
  }
}

/// Finds the old folders and keys in text: each old folder as a plain path, as JSON writes it (`\/`) and
/// percent-encoded as a file URL holds it, ignoring case, ending at a whole component (`command-os` does not
/// match `command-os-lanes` or `command-os.worktrees`); and each old key as it is.
struct ResidueText {
  let move: ProjectMove
  private let paths: [[UInt8]]
  private let keys: [[UInt8]]

  init(move: ProjectMove, oldKeys: [ProjectMoveOldKey]) {
    self.move = move
    let roots = move.rootPairs.map(\.old)
    var forms: Set<String> = []
    for root in roots {
      forms.insert(root)
      forms.insert(root.replacingOccurrences(of: "/", with: "\\/"))
      if let encoded = root.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) { forms.insert(encoded) }
    }
    paths = forms.sorted().map { Array($0.lowercased().utf8) }
    keys = Set(oldKeys.map(\.key)).sorted().map { Array($0.lowercased().utf8) }
  }

  /// A keyed value in an old folder, ignoring case whatever the volume does.
  func isOldPath(_ path: String) -> Bool {
    move.rootPairs.contains { PathComponents.tail(of: path, under: $0.old, ignoringCase: true) != nil }
  }

  /// How many times an old path or key appears in `data`.
  func hits(in data: Data) -> Int {
    let text = data.map { $0 >= 65 && $0 <= 90 ? $0 + 32 : $0 }
    var count = 0
    for needle in paths { count += occurrences(of: needle, in: text, wholeComponent: true) }
    for needle in keys { count += occurrences(of: needle, in: text, wholeComponent: false) }
    return count
  }

  private func occurrences(of needle: [UInt8], in text: [UInt8], wholeComponent: Bool) -> Int {
    guard !needle.isEmpty, text.count >= needle.count else { return 0 }
    var count = 0
    var start = 0
    while start + needle.count <= text.count {
      guard text[start] == needle[0], text[start..<(start + needle.count)].elementsEqual(needle) else {
        start += 1
        continue
      }
      let end = start + needle.count
      if !wholeComponent || end == text.count || !Self.continuesName(text[end]) { count += 1 }
      start = end
    }
    return count
  }

  /// A byte that would make the match part of a longer name: a letter, digit, `.`, `_` or `-`.
  private static func continuesName(_ byte: UInt8) -> Bool {
    (byte >= 97 && byte <= 122) || (byte >= 48 && byte <= 57) || byte == 46 || byte == 95 || byte == 45
  }
}
