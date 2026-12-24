import CommandOSShell
import Foundation
import PlaybookCore
import PlaybookRunner
import SessionPaneCore

/// The new form of each stored value. The planner lists the changes; the run makes them with the same
/// functions, so what the dry run shows is what `--go` writes.
enum PlaybookRekey {
  /// `key` with its repository in the new folder; nil when the repository did not move.
  static func rekeyed(_ key: PlaybookKey, _ move: ProjectMove) -> PlaybookKey? {
    move.rewrite(key.repository).map { PlaybookKey(repository: $0, projectSubpath: key.projectSubpath, id: key.id) }
  }

  /// `state.json`'s entries with each moved key re-keyed; the records (and the approvals in them) move with
  /// their keys. Refuses when two entries would end up with one key.
  static func rekeyed(_ states: PlaybookStates, _ move: ProjectMove) throws(ProjectMoveError) -> PlaybookStates {
    let entries = states.entries.map { entry in
      PlaybookStates.Entry(key: rekeyed(entry.key, move) ?? entry.key, record: entry.record)
    }
    let keys = entries.map(\.key)
    if let repeated = keys.first(where: { key in keys.filter { $0 == key }.count > 1 }) {
      throw .twoRecordsOneKey(PlaybookDataFolder.projectKey(for: repeated) + "/" + repeated.id)
    }
    return PlaybookStates(isPauseAll: states.isPauseAll, entries: entries)
  }

  /// The field changes of `state.json`, by `<old project key>/<id>`.
  static func fields(_ states: PlaybookStates, _ move: ProjectMove) -> [ProjectMoveFieldChange] {
    states.entries.compactMap { entry in
      rekeyed(entry.key, move).map { new in
        ProjectMoveFieldChange(
          field: PlaybookDataFolder.projectKey(for: entry.key) + "/" + entry.key.id + " key.repository",
          before: entry.key.repository, after: new.repository)
      }
    }
  }
}

/// A saved session with its project and its own copy in the new folder. Rebuilt through the descriptor's
/// public initializer with EVERY field it has: a test counts the fields, so one added later fails it here
/// before a re-key could drop it.
enum SessionRekey {
  static func rekeyed(_ descriptor: AgentSessionDescriptor, _ move: ProjectMove)
    -> (descriptor: AgentSessionDescriptor, fields: [ProjectMoveFieldChange])
  {
    let id = descriptor.id.uuidString
    var fields: [ProjectMoveFieldChange] = []
    let project = rekeyed(descriptor.project, move, id: id, fields: &fields)
    let worktree = descriptor.worktree.map { rekeyed($0, move, id: id, fields: &fields) }
    guard !fields.isEmpty else { return (descriptor, []) }
    let rebuilt = AgentSessionDescriptor(
      id: descriptor.id, subscription: descriptor.subscription, model: descriptor.model, project: project,
      conversation: descriptor.conversation, worktree: worktree, worktreeRemovedAt: descriptor.worktreeRemovedAt,
      nameOrdinal: descriptor.nameOrdinal, agentID: descriptor.agentID, generation: descriptor.generation,
      rotationOptOut: descriptor.rotationOptOut, nameModel: descriptor.nameModel)
    return (rebuilt, fields)
  }

  /// The project's folder, and its name when the name was the folder's own (`ProjectContext(url:)`).
  private static func rekeyed(
    _ project: ProjectContext, _ move: ProjectMove, id: String, fields: inout [ProjectMoveFieldChange]
  ) -> ProjectContext {
    guard let path = move.rewrite(project.url.path) else { return project }
    let url = URL(fileURLWithPath: path, isDirectory: project.url.hasDirectoryPath)
    fields.append(ProjectMoveFieldChange(field: id + " project.url", before: project.url.path, after: path))
    var name = project.name
    if project.name == project.url.lastPathComponent, url.lastPathComponent != project.name {
      name = url.lastPathComponent
      fields.append(ProjectMoveFieldChange(field: id + " project.name", before: project.name, after: name))
    }
    return ProjectContext(name: name, url: url)
  }

  private static func rekeyed(
    _ worktree: AgentWorktree, _ move: ProjectMove, id: String, fields: inout [ProjectMoveFieldChange]
  ) -> AgentWorktree {
    func moved(_ name: String, _ value: String) -> String {
      guard let new = move.rewrite(value) else { return value }
      fields.append(ProjectMoveFieldChange(field: id + " worktree." + name, before: value, after: new))
      return new
    }
    return AgentWorktree(
      path: moved("path", worktree.path), branch: worktree.branch, baseCommit: worktree.baseCommit,
      baseBranch: worktree.baseBranch, launchDirectory: moved("launchDirectory", worktree.launchDirectory),
      repositoryToplevel: moved("repositoryToplevel", worktree.repositoryToplevel))
  }
}

/// A run record's re-key (B1): its `playbook` key, `projectFolder`, and its copy's `path`, `launchDirectory`
/// and `repositoryToplevel`. A record's fields can only be set inside PlaybookRunner, so the new record is
/// made by its own decoder from the old record's JSON with exactly these fields changed, and the run store
/// saves it.
enum RunRecordRekey {
  /// Each field by its JSON path in `run.json`.
  static let repositoryField = "playbook.repository"
  static let projectFolderField = "projectFolder"
  static let copyFields = ["copy.worktree.path", "copy.worktree.launchDirectory", "copy.worktree.repositoryToplevel"]

  static func fields(_ record: PlaybookRunRecord, _ move: ProjectMove) -> [ProjectMoveFieldChange] {
    let worktree = record.copy?.worktree
    let values: [(String, String?)] = [
      (repositoryField, record.playbook.repository), (projectFolderField, record.projectFolder),
      (copyFields[0], worktree?.path), (copyFields[1], worktree?.launchDirectory),
      (copyFields[2], worktree?.repositoryToplevel),
    ]
    return values.compactMap { field, value in
      guard let value, let new = move.rewrite(value) else { return nil }
      return ProjectMoveFieldChange(field: field, before: value, after: new)
    }
  }

  /// `record` with `fields` set: its JSON (the owner's encoding) changed at exactly those paths, each checked
  /// to hold its `before` value first, and read back by the owner's decoder. Every other field must come back
  /// the same.
  static func rewritten(_ record: PlaybookRunRecord, _ fields: [ProjectMoveFieldChange], file: String)
    throws(ProjectMoveError) -> PlaybookRunRecord
  {
    do {
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.sortedKeys]
      let before = try encoder.encode(record)
      guard var tree = try JSONSerialization.jsonObject(with: before) as? [String: Any] else {
        throw ProjectMoveError.rekeyNotExact(file)
      }
      for change in fields {
        let path = change.field.split(separator: ".").map(String.init)
        guard JSONTree.string(at: path, in: tree) == change.before else { throw ProjectMoveError.rekeyNotExact(file) }
        tree = JSONTree.setting(change.after, at: path, in: tree)
      }
      let after = try JSONDecoder().decode(PlaybookRunRecord.self, from: try JSONSerialization.data(withJSONObject: tree))
      guard try JSONTree.sameOutside(fields.map(\.field), before, try encoder.encode(after)) else {
        throw ProjectMoveError.rekeyNotExact(file)
      }
      return after
    } catch let error as ProjectMoveError {
      throw error
    } catch {
      // The record's own encoding or decoding failed: nothing was read wrong, and nothing is written.
      throw .rekeyNotExact(file)
    }
  }
}

/// Edits of a JSON object tree (`JSONSerialization`'s, which keeps 64-bit integers exact).
enum JSONTree {
  static func string(at path: [String], in tree: [String: Any]) -> String? {
    guard let first = path.first else { return nil }
    if path.count == 1 { return tree[first] as? String }
    guard let child = tree[first] as? [String: Any] else { return nil }
    return string(at: Array(path.dropFirst()), in: child)
  }

  static func setting(_ value: String, at path: [String], in tree: [String: Any]) -> [String: Any] {
    guard let first = path.first else { return tree }
    var copy = tree
    if path.count == 1 {
      copy[first] = value
    } else if let child = tree[first] as? [String: Any] {
      copy[first] = setting(value, at: Array(path.dropFirst()), in: child)
    }
    return copy
  }

  /// The two encodings are the same once the fields at `paths` are taken out of both.
  static func sameOutside(_ paths: [String], _ lhs: Data, _ rhs: Data) throws -> Bool {
    guard var left = try JSONSerialization.jsonObject(with: lhs) as? [String: Any],
      var right = try JSONSerialization.jsonObject(with: rhs) as? [String: Any]
    else { return false }
    for path in paths.map({ $0.split(separator: ".").map(String.init) }) {
      left = removing(path, from: left)
      right = removing(path, from: right)
    }
    return NSDictionary(dictionary: left).isEqual(to: right)
  }

  private static func removing(_ path: [String], from tree: [String: Any]) -> [String: Any] {
    guard let first = path.first else { return tree }
    var copy = tree
    if path.count == 1 {
      copy[first] = nil
    } else if let child = tree[first] as? [String: Any] {
      copy[first] = removing(Array(path.dropFirst()), from: child)
    }
    return copy
  }
}
