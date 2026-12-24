import AgentStateCore
import Foundation
import PlaybookCore
import PlaybookRunner
import SessionPaneCore

/// Computes the plan (plan §4.12) from what the data folder STORES, never from a fresh path string: every
/// old key is the owner's key of a stored path — `ProjectKey(projectRoot:)` of each stored project root,
/// `PlaybookDataFolder.projectKey(for:)` of each stored playbook key — and each old key's folder is checked
/// (a missing one is listed, not guessed). Reads only: nothing is written.
public enum ProjectMovePlanner {
  /// `carrying` is the saved plan's message keys (`--go`): a stored root they name keeps its keys, never
  /// made again from a path that is gone. Without it (the dry run) each key is made from the disk.
  public static func plan(
    _ move: ProjectMove, sources: ProjectMoveSources, defaults: ProjectMoveDefaults = .none,
    carrying carried: [ProjectMoveMessageKey]? = nil
  ) throws(ProjectMoveError) -> ProjectMovePlan {
    let stored = try StoredProjectState.read(sources)
    let messageKeys = messageKeys(move, stored, defaults, carrying: carried)
    let playbooks = try folderPlan(
      .playbooks, pairs: playbookKeyPairs(move, stored), existing: stored.playbookFolders, sources: sources)
    let messagePairs = messageKeys.filter { $0.old != $0.new }.map { KeyPair(old: $0.old, new: $0.new, project: $0.project) }
    let messages = try folderPlan(.messages, pairs: messagePairs, existing: stored.messageFolders, sources: sources)
    let runs = runChanges(move, stored, sources)
    let state = try stateChange(move, stored, sources)
    let sessions = sessionsChange(move, stored, sources)
    let isPlaybooksChanged = !playbooks.moves.isEmpty || !runs.isEmpty || state != nil
    let oldKeys = (playbooks.moves.map(\.from) + playbooks.missing.map(\.key)).map {
      ProjectMoveOldKey(kind: .playbooks, key: $0)
    } + (messages.moves.map(\.from) + messages.missing.map(\.key)).map { ProjectMoveOldKey(kind: .messages, key: $0) }
    return ProjectMovePlan(
      move: move, folderMoves: playbooks.moves + messages.moves, missingFolders: playbooks.missing + messages.missing,
      fileChanges: runs + [state, sessions].compactMap { $0 },
      heldRunsIndexSHA256: isPlaybooksChanged ? stored.heldRunsSHA256 : nil, defaults: defaults.changes,
      oldKeys: oldKeys, messageKeys: messageKeys, leftBehind: leftBehind(move, stored, defaults), notes: stored.notes)
  }

  // MARK: Keys

  /// An old key, its new key, and the stored project path it came from.
  struct KeyPair: Hashable {
    let old: String
    let new: String
    let project: String
  }

  /// Every stored playbook key in a moved folder: `state.json`'s and every run record's.
  static func playbookKeyPairs(_ move: ProjectMove, _ stored: StoredProjectState) -> [KeyPair] {
    let keys = Set(stored.states.entries.map(\.key) + stored.runs.map(\.record.playbook))
    return keys.compactMap { key in
      PlaybookRekey.rekeyed(key, move).map { new in
        KeyPair(
          old: PlaybookDataFolder.projectKey(for: key), new: PlaybookDataFolder.projectKey(for: new),
          project: PlaybookDataFolder.projectPath(for: key))
      }
    }
  }

  /// Every stored project root, by kind: the saved sessions' projects, the playbooks' projects, the run
  /// records' project folders and the defaults' recents.
  static func storedRoots(_ stored: StoredProjectState, _ defaults: ProjectMoveDefaults)
    -> [(kind: ProjectMoveLeftBehind.Kind, path: String)]
  {
    stored.descriptors.map { (.savedSession, $0.project.url.path) }
      + stored.states.entries.map { (.playbook, PlaybookDataFolder.projectPath(for: $0.key)) }
      + stored.runs.flatMap { [(.runRecord, PlaybookDataFolder.projectPath(for: $0.record.playbook)), (.runRecord, $0.record.projectFolder)] }
      + defaults.projectPaths.map { (.recentProject, $0) }
  }

  /// Each stored project root in a moved folder with its message keys. The old key is the owner's
  /// `ProjectKey(projectRoot:)`, as the messaging service made it from the path on disk; the new one is the
  /// owner's key of where that path resolves now, in the new folder. A carried root keeps its keys.
  static func messageKeys(
    _ move: ProjectMove, _ stored: StoredProjectState, _ defaults: ProjectMoveDefaults,
    carrying carried: [ProjectMoveMessageKey]?
  ) -> [ProjectMoveMessageKey] {
    let known = Dictionary((carried ?? []).map { ($0.project, $0) }, uniquingKeysWith: { first, _ in first })
    let roots = Set(storedRoots(stored, defaults).map(\.path)).filter(move.isMoved)
    return roots.map { root in
      if let key = known[root] { return key }
      let old = ProjectKey(projectRoot: URL(fileURLWithPath: root, isDirectory: true)).rawValue
      let new = move.rewrite(ResolvedPath.of(root)).map {
        ProjectKey(projectRoot: URL(fileURLWithPath: $0, isDirectory: true)).rawValue
      }
      return ProjectMoveMessageKey(project: root, old: old, new: new ?? old)
    }.sorted()
  }

  /// Every stored project root in the lanes' folder (Q5): it moves without a re-key.
  static func leftBehind(_ move: ProjectMove, _ stored: StoredProjectState, _ defaults: ProjectMoveDefaults)
    -> [ProjectMoveLeftBehind]
  {
    storedRoots(stored, defaults).compactMap { kind, path in
      PathComponents.tail(of: path, under: move.oldLanesRoot, ignoringCase: !move.isCaseSensitive)
        .map { _ in ProjectMoveLeftBehind(kind: kind, project: path) }
    }
  }

  /// Each old key whose folder is there moves to its new key; one that is not is listed. Refuses when one
  /// old key would go two ways, two folders would go to one key, or the new key's folder is already there.
  static func folderPlan(
    _ kind: ProjectMoveFolderKind, pairs: [KeyPair], existing: Set<String>, sources: ProjectMoveSources
  ) throws(ProjectMoveError) -> (moves: [ProjectMoveFolder], missing: [ProjectMoveMissingFolder]) {
    let byOld = Dictionary(grouping: pairs, by: \.old)
    var moves: [ProjectMoveFolder] = []
    var missing: [ProjectMoveMissingFolder] = []
    for (old, group) in byOld {
      let news = Set(group.map(\.new))
      guard news.count == 1, let new = news.first else { throw .oneKeyTwoWays(old, news.sorted()) }
      let projects = Set(group.map(\.project)).sorted()
      guard existing.contains(old) else {
        missing.append(ProjectMoveMissingFolder(kind: kind, key: old, projects: projects))
        continue
      }
      let folder = sources.folder(of: kind).appendingPathComponent(old, isDirectory: true)
      moves.append(
        ProjectMoveFolder(
          kind: kind, from: old, to: new, projects: projects, fileID: StoredProjectState.fileID(of: folder)))
    }
    for (new, group) in Dictionary(grouping: moves, by: \.to) {
      guard group.count == 1 else { throw .twoFoldersOneKey(new, group.map(\.relativeFrom).sorted()) }
      if existing.contains(new) { throw .newKeyFolderExists(kind.folderName + "/" + new) }
    }
    return (moves, missing)
  }

  // MARK: Files

  static func runChanges(_ move: ProjectMove, _ stored: StoredProjectState, _ sources: ProjectMoveSources)
    -> [ProjectMoveFileChange]
  {
    let runStore = PlaybookRunStore(folder: sources.playbooks)
    return stored.runs.compactMap { run in
      let fields = RunRecordRekey.fields(run.record, move)
      guard !fields.isEmpty else { return nil }
      let key = PlaybookRekey.rekeyed(run.record.playbook, move) ?? run.record.playbook
      let after = (try? runStore.runFolder(for: key, runID: run.record.runID))?
        .appendingPathComponent(PlaybookRunFile.run.rawValue)
      return ProjectMoveFileChange(
        kind: .runRecord, path: sources.relative(run.file), pathAfter: after.map(sources.relative) ?? "",
        sha256: run.sha256, fields: fields)
    }
  }

  static func stateChange(_ move: ProjectMove, _ stored: StoredProjectState, _ sources: ProjectMoveSources)
    throws(ProjectMoveError) -> ProjectMoveFileChange?
  {
    let fields = PlaybookRekey.fields(stored.states, move)
    guard !fields.isEmpty, let sha = stored.stateSHA256 else { return nil }
    _ = try PlaybookRekey.rekeyed(stored.states, move)
    let path = sources.relative(sources.playbooks.stateFile)
    return ProjectMoveFileChange(kind: .playbookState, path: path, pathAfter: path, sha256: sha, fields: fields)
  }

  static func sessionsChange(_ move: ProjectMove, _ stored: StoredProjectState, _ sources: ProjectMoveSources)
    -> ProjectMoveFileChange?
  {
    let fields = stored.descriptors.flatMap { SessionRekey.rekeyed($0, move).fields }
    guard !fields.isEmpty, let sha = stored.sessionsSHA256 else { return nil }
    let path = sources.relative(sources.sessionsFile)
    return ProjectMoveFileChange(kind: .savedSessions, path: path, pathAfter: path, sha256: sha, fields: fields)
  }
}
