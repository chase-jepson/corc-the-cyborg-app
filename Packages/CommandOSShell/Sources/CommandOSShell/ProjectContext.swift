import Foundation

/// A project is simply a folder on disk that Chase directs agents against. This is the shared handle
/// the app shell passes to every feature lane (session panes, file workspace, git panel, orchestration)
/// so they all agree on which project they are rendering. Identity is the folder URL — a project is
/// its directory, never a PID or window.
public struct ProjectContext: Identifiable, Hashable, Sendable, Codable {
  /// Stable identity for the lifetime of a run. Derived from the folder path so reopening the same
  /// folder is the same project.
  public var id: String { url.path }
  public let name: String
  public let url: URL

  public init(name: String, url: URL) {
    self.name = name
    self.url = url
  }

  /// Build a project from a folder URL, taking the folder's own name as the display name.
  public init(url: URL) {
    self.init(name: url.lastPathComponent, url: url)
  }

  /// The folder's path as the window subtitle shows it: a leading `home` reads as `~`, on a whole
  /// path-component match only (`/a/home2` is not under `/a/home`).
  public func displayPath(home: String) -> String {
    let path = url.path
    guard !home.isEmpty, path == home || path.hasPrefix(home + "/") else { return path }
    return "~" + path.dropFirst(home.count)
  }
}
