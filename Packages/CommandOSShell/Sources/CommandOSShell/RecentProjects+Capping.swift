extension RecentProjects {
  /// The list after it grew past `limit`: the oldest projects drop off, except those in `keeping` — the
  /// project just opened, and projects whose editor tabs hold unsaved edits (their tabs are remembered,
  /// so the edits must stay reachable from the project menu). When too few may drop, the list stays
  /// longer than `limit`.
  public static func capped(
    _ projects: [ProjectContext], limit: Int, keeping: Set<ProjectContext.ID>
  ) -> [ProjectContext] {
    var excess = projects.count - limit
    guard excess > 0 else { return projects }
    var kept: [ProjectContext] = []
    for project in projects.reversed() {
      if excess > 0, !keeping.contains(project.id) {
        excess -= 1
      } else {
        kept.insert(project, at: 0)
      }
    }
    return kept
  }
}
