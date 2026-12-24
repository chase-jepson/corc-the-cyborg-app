extension RecentProjects {
  /// Settings ▸ General ▸ Clear Recent Projects: the recents that stay, in their order — the open
  /// project, and every project with a running shell or agent, whose sessions could otherwise not be
  /// reached from the sidebar (owner call 2026-09-30). A running project that is not a recent is not
  /// added.
  public static func keptWhenClearing(
    _ projects: [ProjectContext], open: ProjectContext.ID?, withRunningSessions running: Set<ProjectContext.ID>
  ) -> [ProjectContext] {
    projects.filter { $0.id == open || running.contains($0.id) }
  }
}
