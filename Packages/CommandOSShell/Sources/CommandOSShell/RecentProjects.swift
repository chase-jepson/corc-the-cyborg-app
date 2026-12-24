import Foundation

/// The recent-projects list saved between launches. A project whose folder is missing — on a drive that
/// is not connected, moved, deleted, or blocked by folder permissions — stays in the list.
public enum RecentProjects {
  /// The recents whose folder is missing. It stats every folder, and a stale network mount can block a
  /// stat for a long time, so call it off the main thread.
  public static func missing(
    _ projects: [ProjectContext], directoryExists: (String) -> Bool = RecentProjects.isDirectory
  ) -> Set<ProjectContext.ID> {
    Set(projects.filter { !directoryExists($0.url.path) }.map(\.id))
  }

  /// The project to open at launch: the one open at the last quit (`lastOpen`) while it is still a
  /// recent and its folder is there; otherwise the most recent one whose folder is there (nil when none
  /// is). A missing one is skipped with no error.
  public static func launchSelection(
    _ projects: [ProjectContext], missing: Set<ProjectContext.ID>, lastOpen: ProjectContext.ID? = nil
  ) -> ProjectContext.ID? {
    if let lastOpen, !missing.contains(lastOpen), projects.contains(where: { $0.id == lastOpen }) {
      return lastOpen
    }
    return projects.first { !missing.contains($0.id) }?.id
  }

  /// The menu title of each recent: its folder name, plus its parent folder's name when another
  /// recent has the same folder name ("app — a", "app — b").
  public static func menuTitles(_ projects: [ProjectContext]) -> [ProjectContext.ID: String] {
    let nameCounts = Dictionary(projects.map { ($0.name, 1) }, uniquingKeysWith: +)
    return Dictionary(
      projects.map { project in
        let isShared = (nameCounts[project.name] ?? 0) > 1
        let parent = project.url.deletingLastPathComponent().lastPathComponent
        return (project.id, isShared ? "\(project.name) — \(parent)" : project.name)
      },
      uniquingKeysWith: { first, _ in first })
  }

  public static func isDirectory(_ path: String) -> Bool {
    var isDirectory: ObjCBool = false
    return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
  }
}
