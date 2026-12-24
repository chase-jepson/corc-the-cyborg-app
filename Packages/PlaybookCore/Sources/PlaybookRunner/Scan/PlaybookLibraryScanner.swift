import CommandOSShell
import Darwin
import Foundation
import GitPanelCore
import PlaybookCore
import WorktreeCore

/// Where a recent project sits in git, which decides its playbooks' keys (plan §3.1).
public struct ProjectRepository: Equatable, Sendable {
  /// The canonical path of the repository's main worktree.
  public let repository: String
  /// The project folder inside its worktree; "" at the root.
  public let projectSubpath: String
  /// The project folder is in a linked worktree (a `cos/` copy opened as a project), not the main one.
  public let isLinkedWorktree: Bool

  public init(repository: String, projectSubpath: String, isLinkedWorktree: Bool) {
    self.repository = repository
    self.projectSubpath = projectSubpath
    self.isLinkedWorktree = isLinkedWorktree
  }

  public func key(id: String) -> PlaybookKey {
    PlaybookKey(repository: repository, projectSubpath: projectSubpath, id: id)
  }
}

/// What the scan found for one recent project.
public enum ScannedProjectPlace: Equatable, Sendable {
  /// Its playbooks are scheduled from here.
  case listed(ProjectRepository)
  /// Another recent already lists the same repository folder (`folder`): this one is read-only and
  /// never scheduled (one repo, one schedule). Its playbooks share the listed project's keys.
  case copyOfListed(ProjectRepository, listedFolder: URL)
  /// Not in a Git repository: a run needs its own copy (§3.3 step 5), so none runs. Its keys use the
  /// folder's own canonical path.
  case notInGitRepository
  /// A repository WorktreeCore cannot make copies of (bare, a submodule), with which kind it is as a
  /// sentence. Its keys use the folder's own canonical path.
  case unsupportedRepository(String)

  public var repository: ProjectRepository? {
    switch self {
    case .listed(let repository), .copyOfListed(let repository, _): repository
    case .notInGitRepository, .unsupportedRepository: nil
    }
  }
}

/// One playbook folder in a project.
public struct ScannedPlaybook: Equatable, Sendable {
  public let key: PlaybookKey
  /// `<project>/.commandos/playbooks/<id>/PLAYBOOK.md`.
  public let fileURL: URL
  public let result: Result

  public enum Result: Equatable, Sendable {
    case valid(PlaybookDefinition)
    /// Why it is Invalid (with the line when there is one).
    case invalid(String)
  }

  /// What `PlaybookRecord.scanned` takes.
  public var scan: PlaybookScan {
    switch result {
    case .valid(let definition): .valid(spendLinesHash: definition.spendLinesHash)
    case .invalid: .invalid
    }
  }
}

public struct ScannedProject: Equatable, Sendable {
  /// The recent's folder, canonical.
  public let folder: URL
  public let place: ScannedProjectPlace
  /// Its playbooks, by id. Empty when it has no `.commandos/playbooks` folder.
  public let playbooks: [ScannedPlaybook]
  /// Why its `.commandos/playbooks` folder can't be read; nil when it can (or is not there).
  public let unreadable: String?

  /// The key base its playbooks are recorded under; nil for a project whose state the scan must not
  /// change (a copy of a listed one, an unreadable folder).
  var recordedBase: (repository: String, projectSubpath: String)? {
    guard unreadable == nil else { return nil }
    switch place {
    case .listed(let repository): return (repository.repository, repository.projectSubpath)
    case .notInGitRepository, .unsupportedRepository: return (folder.path, "")
    case .copyOfListed: return nil
    }
  }
}

/// One pass over the recents (plan §3.10 library scan).
public struct PlaybookLibraryScan: Equatable, Sendable {
  /// One per recent whose folder is there, in recents order.
  public let projects: [ScannedProject]

  /// What the scan changes in `state.json` — state only (§3.10): a new playbook → Off (D11); one no
  /// longer there → Missing; an unparsable one → Invalid; spend lines changed on an On or Paused one
  /// → Needs review (D9). Only projects the scan could read change anything: a copy of a listed
  /// project, or an unreadable playbooks folder, never marks a playbook Missing. Playbooks of
  /// projects not scanned (dropped from recents, folder gone) are left as they are.
  public func applied(to states: PlaybookStates, now: Date) -> PlaybookStates {
    var result = states
    for project in projects {
      guard let base = project.recordedBase else { continue }
      var seen = Set<String>()
      for playbook in project.playbooks {
        seen.insert(playbook.key.id)
        let current = result.record(for: playbook.key) ?? .discovered
        let scanned = current.scanned(playbook.scan, now: now)
        if scanned != current || result.record(for: playbook.key) == nil {
          result = result.setting(scanned, for: playbook.key)
        }
      }
      for entry in result.entries
      where entry.key.repository == base.repository && entry.key.projectSubpath == base.projectSubpath
        && !seen.contains(entry.key.id)
      {
        let missing = entry.record.scanned(.missing, now: now)
        if missing != entry.record { result = result.setting(missing, for: entry.key) }
      }
    }
    return result
  }
}

/// Scans the recents' `.commandos/playbooks/` folders (plan §3.1, §3.10). Reads only: git facts, folder
/// names and each `PLAYBOOK.md` (through `PlaybookFolderReader`, so a link never reads a file outside
/// the folder). Reference files are read by the run, not here.
public struct PlaybookLibraryScanner: Sendable {
  private let git: any GitCommandRunning

  public init(git: any GitCommandRunning) {
    self.git = git
  }

  /// Production: the real git runner (GIT_* stripped, C locale).
  public init(launchEnvironment: ProcessLaunchEnvironment) {
    self.init(
      git: GitCommandRunner(
        launchEnvironment: launchEnvironment, environmentOverrides: WorktreeCreator.gitEnvironmentOverrides))
  }

  /// One repository folder, one schedule: when several recents resolve to the same repository folder
  /// (a `cos/` copy opened as a project, the same folder through a link), the one in the main
  /// worktree is listed — or the first one, when none is — and the others are `copyOfListed`.
  public func scan(recents: [URL]) async -> PlaybookLibraryScan {
    var folders: [URL] = []
    for recent in recents {
      var isFolder: ObjCBool = false
      guard FileManager.default.fileExists(atPath: recent.path, isDirectory: &isFolder), isFolder.boolValue else {
        continue
      }
      let canonical = URL(fileURLWithPath: PathIdentity.canonical(recent.path), isDirectory: true)
      if !folders.contains(where: { PathIdentity.same($0.path, canonical.path) }) { folders.append(canonical) }
    }
    var places: [ScannedProjectPlace] = []
    for folder in folders { places.append(await place(of: folder)) }
    let deduped = Self.deduplicated(folders: folders, places: places)
    return PlaybookLibraryScan(
      projects: zip(folders, deduped).map { folder, place in
        let base = place.repository.map { ($0.repository, $0.projectSubpath) } ?? (folder.path, "")
        let (playbooks, unreadable) = Self.playbooks(in: folder, repository: base.0, projectSubpath: base.1)
        return ScannedProject(folder: folder, place: place, playbooks: playbooks, unreadable: unreadable)
      })
  }

  static func deduplicated(folders: [URL], places: [ScannedProjectPlace]) -> [ScannedProjectPlace] {
    var listed: [String: Int] = [:]
    func base(_ repository: ProjectRepository) -> String { repository.repository + "\n" + repository.projectSubpath }
    // The main worktree first, then the rest, each in recents order.
    let order = places.indices.sorted { lhs, rhs in
      let left = places[lhs].repository?.isLinkedWorktree ?? false
      let right = places[rhs].repository?.isLinkedWorktree ?? false
      return left == right ? lhs < rhs : !left
    }
    var result = places
    for index in order {
      guard case .listed(let repository) = places[index] else { continue }
      if let first = listed[base(repository)] {
        result[index] = .copyOfListed(repository, listedFolder: folders[first])
      } else {
        listed[base(repository)] = index
      }
    }
    return result
  }

  private func place(of folder: URL) async -> ScannedProjectPlace {
    guard let toplevel = await output(GitCommand.showToplevel(), in: folder) else {
      // A bare repository has no worktree, so `--show-toplevel` fails in it too.
      guard await output(GitCommand.isBareRepository(), in: folder) == "true" else { return .notInGitRepository }
      return .unsupportedRepository(await unsupportedKind(of: folder))
    }
    guard let common = await output(GitCommand.gitCommonDir(), in: folder),
      (common as NSString).lastPathComponent == ".git"
    else { return .unsupportedRepository(await unsupportedKind(of: folder)) }
    let main = PathIdentity.canonical((common as NSString).deletingLastPathComponent)
    let prefix = await output(GitCommand.showPrefix(), in: folder) ?? ""
    return .listed(
      ProjectRepository(
        repository: main, projectSubpath: prefix.trimmingCharacters(in: CharacterSet(charactersIn: "/")),
        isLinkedWorktree: !PathIdentity.same(toplevel, main)))
  }

  /// Which kind of repository Corc can't copy, as the sentence the window starts its note with
  /// (`PlaybookStatusText.unsupportedRepository`). WorktreeCore decides it, as for an Own-copy launch.
  private func unsupportedKind(of folder: URL) async -> String {
    await UnsupportedRepositoryKind.of(folder) { arguments, folder in await output(arguments, in: folder) }.sentence
  }

  /// The first line git printed; nil when it failed. (`--show-prefix` prints an empty line at the
  /// root, which reads as "".)
  private func output(_ arguments: [String], in folder: URL) async -> String? {
    guard let result = try? await git.run(arguments, in: folder) else { return nil }
    return GitOutput.line(result.standardOutput)
  }

  // MARK: Playbook folders

  static func playbooks(in project: URL, repository: String, projectSubpath: String) -> ([ScannedPlaybook], String?) {
    let folder = project.appendingPathComponent(PlaybookFolderReader.playbooksPath, isDirectory: true)
    var info = stat()
    guard lstat(folder.path, &info) == 0 else {
      return errno == ENOENT ? ([], nil) : ([], "\(PlaybookFolderReader.playbooksPath) can't be read.")
    }
    // A linked `.commandos` or `playbooks` folder would list another folder's names.
    guard info.st_mode & S_IFMT == S_IFDIR, let real = realPath(folder.path), let realProject = realPath(project.path),
      real == realProject + "/" + PlaybookFolderReader.playbooksPath
    else { return ([], "\(PlaybookFolderReader.playbooksPath) is a link or not a folder.") }
    guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else {
      return ([], "\(PlaybookFolderReader.playbooksPath) can't be read.")
    }
    let reader = PlaybookFolderReader()
    let playbooks = names.filter { !$0.hasPrefix(".") }.sorted().compactMap { id -> ScannedPlaybook? in
      var entry = stat()
      let path = folder.appendingPathComponent(id).path
      guard lstat(path, &entry) == 0 else { return nil }
      let kind = entry.st_mode & S_IFMT
      // Loose files beside the playbook folders (a README) are not playbooks; a link is shown Invalid.
      guard kind == S_IFDIR || kind == S_IFLNK else { return nil }
      let key = PlaybookKey(repository: repository, projectSubpath: projectSubpath, id: id)
      let file = folder.appendingPathComponent(id, isDirectory: true).appendingPathComponent(PlaybookParser.fileName)
      return ScannedPlaybook(key: key, fileURL: file, result: read(id: id, project: project, reader: reader))
    }
    return (playbooks, nil)
  }

  private static func read(id: String, project: URL, reader: PlaybookFolderReader) -> ScannedPlaybook.Result {
    if let problem = PlaybookID.problem(id) { return .invalid(problem) }
    do {
      return .valid(try PlaybookParser.parse(id: id, contents: try reader.playbookFile(id: id, project: project)))
    } catch {
      return .invalid(PlaybookRun.describe(error))
    }
  }

  private static func realPath(_ path: String) -> String? {
    guard let real = realpath(path, nil) else { return nil }
    defer { free(real) }
    return String(cString: real)
  }
}
