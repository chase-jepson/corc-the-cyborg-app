import Foundation

/// A single entry in a project's file tree — a file or a directory with its already-built children.
public struct FileNode: Sendable, Equatable, Identifiable {
  public enum Kind: Sendable, Equatable {
    /// A file, or a link to a file.
    case file
    case directory
    /// A link to a folder, or a link whose target is gone; `destination` as the link reads. Listed, never
    /// followed (QA pass 5 B1): a link can loop back to a folder above it, or lead out of the project,
    /// and the tree's watcher does not see inside its target. So quick open, project search and New
    /// File never reach through it.
    case link(destination: String)
    /// A folder that could not be listed (no permission, or it went away while being read). One such
    /// folder used to stop the whole tree.
    case unreadable(reason: String)
  }

  public let name: String
  public let url: URL
  public let kind: Kind
  public let children: [FileNode]
  /// Git's exclude rules match this path. It stays in the tree but is dimmed and skipped by content search.
  public let isGitIgnored: Bool

  public init(name: String, url: URL, kind: Kind, children: [FileNode] = [], isGitIgnored: Bool = false) {
    self.name = name
    self.url = url
    self.kind = kind
    self.children = children
    self.isGitIgnored = isGitIgnored
  }

  public var id: URL { url }

  /// `children` for a directory, `nil` for a file — regardless of what `children` happens to hold.
  /// SwiftUI's `List`/`OutlineGroup` `children:` keypath needs `nil` to suppress a disclosure control
  /// on leaf rows; keying that off `kind` rather than `children.isEmpty` fails safe against a
  /// malformed node instead of silently drawing an empty expand arrow on a file.
  public var displayChildren: [FileNode]? {
    kind == .directory ? children : nil
  }

  /// Every FILE at or under this node, depth-first in tree order (directories themselves excluded).
  /// This is the flat candidate list quick-open (⌘P) fuzzy-matches against.
  public var flattenedFiles: [FileNode] {
    switch kind {
    case .file:
      return [self]
    case .directory:
      return children.flatMap { $0.flattenedFiles }
    case .link, .unreadable:
      return []
    }
  }

  /// Search candidates. Each file follows Git's own decision, including tracked files that Git
  /// exempts inside an otherwise ignored directory.
  public var flattenedSearchableFiles: [FileNode] {
    switch kind {
    case .file: return isGitIgnored ? [] : [self]
    case .directory: return children.flatMap { $0.flattenedSearchableFiles }
    case .link, .unreadable: return []
    }
  }

  /// What the tree says about an entry it lists but does not open; nil for a file or a folder.
  public var note: String? {
    if isGitIgnored { return "Ignored by Git. Shown in Files, omitted from project content search." }
    switch kind {
    case .file, .directory:
      return nil
    case .link(let destination):
      return "A link to “\(destination)”. Corc lists links to folders but does not open them."
    case .unreadable(let reason):
      return "Corc can't read this folder. \(reason)"
    }
  }

  /// The node for `url`: this one or one under it; nil when the tree does not list it.
  public func node(at url: URL) -> FileNode? {
    if self.url == url { return self }
    for child in children {
      if let found = child.node(at: url) { return found }
    }
    return nil
  }
}
