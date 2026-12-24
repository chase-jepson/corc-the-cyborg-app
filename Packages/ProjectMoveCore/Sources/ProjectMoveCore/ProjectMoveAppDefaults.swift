import FileWorkspaceCore
import Foundation

/// One App default that stores paths (MV2's defaults part, plan §4.12): its key, which the App's glue gives
/// from the App's own constants, and the form the App stores it in.
public struct ProjectMoveAppDefault: Equatable, Sendable {
  public enum Form: String, Sendable {
    /// One path, a string: the project open at the last quit.
    case path
    /// Paths in order, a string array: the recent projects.
    case pathList
    /// Each project's remembered tabs by project path, `[String: RememberedTabs]` as JSON data
    /// (FileWorkspaceCore's `RememberedTabs`, the owner of the form).
    case tabLists
  }

  public let key: String
  public let form: Form
  /// Its paths are project folders: their message keys move too (the recents and the last project).
  public let holdsProjects: Bool

  public init(key: String, form: Form, holdsProjects: Bool) {
    self.key = key
    self.form = form
    self.holdsProjects = holdsProjects
  }
}

/// The defaults part of the plan, from the values stored now: each path in a moved folder rewritten with
/// `ProjectMove.rewrite`, the rest kept as stored. Pure: it reads nothing but `stored` and never the disk, so the
/// dry run and `--go` make the same part from the same values (the plan's hash covers it).
///
/// A value of another type, or tab lists that can't be read, stay as they are. Two stored spellings of one
/// folder become one path after the rewrite: the list keeps the first, and the tab lists keep the list of the
/// spelling the recents keep (the one that comes first in them; else the old key that sorts first). Each change holds the value before and after in its text form (`text(of:form:)`): a path as
/// it is, a path list as a JSON array, tab lists as JSON (after a change, with sorted keys, so the same values
/// always give the same text).
public enum ProjectMoveAppDefaults {
  public static func plan(
    _ move: ProjectMove, keys: [ProjectMoveAppDefault], stored: (String) -> Any?
  ) -> ProjectMoveDefaults {
    var projects: [String] = []
    var changes: [ProjectMoveDefaultsChange] = []
    let recents = keys.first { $0.form == .pathList }.flatMap { stored($0.key) as? [String] } ?? []
    for key in keys {
      let value = stored(key.key)
      if key.holdsProjects { projects += paths(in: value, form: key.form) }
      guard let before = text(of: value, form: key.form),
        let after = rewritten(value, form: key.form, move, recents: recents)
      else {
        continue
      }
      changes.append(ProjectMoveDefaultsChange(key: key.key, before: before, after: after))
    }
    return ProjectMoveDefaults(projectPaths: projects, changes: changes)
  }

  /// A stored value's text form; nil when it is not of `form`.
  public static func text(of value: Any?, form: ProjectMoveAppDefault.Form) -> String? {
    switch form {
    case .path: value as? String
    case .pathList: (value as? [String]).map(encodedList)
    case .tabLists: (value as? Data).map { String(decoding: $0, as: UTF8.self) }
    }
  }

  /// The value to store for a change's text, in `form`; nil when the text is not of `form`.
  public static func value(of text: String, form: ProjectMoveAppDefault.Form) -> Any? {
    switch form {
    case .path: text
    case .pathList: try? JSONDecoder().decode([String].self, from: Data(text.utf8))
    case .tabLists: Data(text.utf8)
    }
  }

  // MARK: Rewrites

  private static func paths(in value: Any?, form: ProjectMoveAppDefault.Form) -> [String] {
    switch form {
    case .path: (value as? String).map { [$0] } ?? []
    case .pathList: value as? [String] ?? []
    case .tabLists: tabLists(value)?.keys.sorted() ?? []
    }
  }

  /// The text after the rewrite; nil when no path of `value` is in a moved folder.
  private static func rewritten(
    _ value: Any?, form: ProjectMoveAppDefault.Form, _ move: ProjectMove, recents: [String]
  ) -> String? {
    switch form {
    case .path:
      return (value as? String).flatMap(move.rewrite)
    case .pathList:
      guard let list = value as? [String], list.contains(where: move.isMoved) else { return nil }
      return encodedList(unique(list.map { move.rewrite($0) ?? $0 }))
    case .tabLists:
      guard let lists = tabLists(value) else { return nil }
      return rewrittenTabLists(lists, move, recents: recents)
    }
  }

  /// Each list under its project's new path. When two old spellings land on one path, the first one in
  /// `recents` keeps its list, as the recents keep that spelling's place.
  private static func rewrittenTabLists(
    _ lists: [String: RememberedTabs], _ move: ProjectMove, recents: [String]
  ) -> String? {
    var place: [String: Int] = [:]
    for (index, path) in recents.enumerated() where place[path] == nil { place[path] = index }
    var isChanged = false
    var result: [String: RememberedTabs] = [:]
    for project in lists.keys.sorted(by: { (place[$0] ?? Int.max, $0) < (place[$1] ?? Int.max, $1) }) {
      let tabs = lists[project]!
      let paths = tabs.paths.map { move.rewrite($0) ?? $0 }
      let active = tabs.activePath.map { move.rewrite($0) ?? $0 }
      let newProject = move.rewrite(project) ?? project
      isChanged = isChanged || newProject != project || paths != tabs.paths || active != tabs.activePath
      guard result[newProject] == nil else { continue }
      result[newProject] = RememberedTabs(paths: unique(paths), activePath: active)
    }
    guard isChanged else { return nil }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    // Strings only: it cannot fail.
    return (try? encoder.encode(result)).map { String(decoding: $0, as: UTF8.self) }
  }

  /// The tab lists stored, read as the owner reads them; nil when they can't be read.
  private static func tabLists(_ value: Any?) -> [String: RememberedTabs]? {
    guard let data = value as? Data else { return nil }
    return try? JSONDecoder().decode([String: RememberedTabs].self, from: data)
  }

  private static func unique(_ list: [String]) -> [String] {
    var seen: Set<String> = []
    return list.filter { seen.insert($0).inserted }
  }

  private static func encodedList(_ list: [String]) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.withoutEscapingSlashes]
    return (try? encoder.encode(list)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
  }
}
