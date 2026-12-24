import Foundation

/// The order Corc numbers panes in ("pane 1", "pane 2"): the same order in the counts and in the name map, so the
/// number the model says and the label put back match. It is NOT the grid's own order (a grid shows one project).
/// It is the order of the projects the app lists, each project's panes in launch order, then any pane no listed
/// project holds, sorted by id so the order is stable between two questions.
public enum CorcPaneOrder {
  /// `all`: every pane id. `groups`: the panes of each listed project, in the project order, each in launch
  /// order. An id in `groups` that is not in `all`, and a second mention of an id, are dropped.
  public static func ordered(all: [UUID], groups: [[UUID]]) -> [UUID] {
    let known = Set(all)
    var seen = Set<UUID>()
    var result: [UUID] = []
    for id in groups.joined() where known.contains(id) && seen.insert(id).inserted {
      result.append(id)
    }
    let leftovers = known.subtracting(seen).sorted { $0.uuidString < $1.uuidString }
    return result + leftovers
  }
}
