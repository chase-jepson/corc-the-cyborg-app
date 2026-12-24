import Foundation

public enum FileTreeError: Error, Sendable, Equatable {
  case rootNotFound(URL)
  case rootIsNotADirectory(URL)
}

/// Plain text, not "The operation couldn’t be completed. (FileWorkspaceCore.FileTreeError error 0.)".
extension FileTreeError: LocalizedError {
  public var errorDescription: String? {
    switch self {
    case .rootNotFound(let root):
      return "The folder “\(root.lastPathComponent)” no longer exists. It may have been moved or deleted."
    case .rootIsNotADirectory(let root):
      return "“\(root.lastPathComponent)” is a file, not a folder."
    }
  }
}

/// Builds a `FileNode` tree from a project root via `FileManager`, skipping ignored names.
///
/// Only the project's own folder can fail the build (QA pass 5 B1). Inside it, a link to a folder is
/// listed and never followed (`FileNode.Kind.link`), and a folder that can't be listed is an entry of
/// its own (`.unreadable`): `contentsOfDirectory(at:)` refuses a link ("Not a directory"), and one
/// such entry used to stop the whole tree.
public struct FileTreeBuilder: Sendable {
  public let ignoreRules: IgnoreRules

  public init(ignoreRules: IgnoreRules = .default) {
    self.ignoreRules = ignoreRules
  }

  public func build(root: URL) throws -> FileNode {
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory) else {
      throw FileTreeError.rootNotFound(root)
    }
    guard isDirectory.boolValue else {
      throw FileTreeError.rootIsNotADirectory(root)
    }
    // The folder the user opened is listed even when it is a link itself. (Listing gives every entry
    // by its real path, /private/tmp/… for /tmp/…, as it always has.)
    let isLink = (try? root.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true
    let children = try entries(of: isLink ? root.resolvingSymlinksInPath() : root).map(node(for:))
    let tree = FileNode(
      name: root.lastPathComponent, url: root, kind: .directory, children: children.sorted(by: Self.isOrderedBefore))
    let ignored = GitIgnoredPaths.find(in: isLink ? root.resolvingSymlinksInPath() : root, nodes: tree)
    return tree.markingGitIgnored(ignored)
  }

  /// A folder with its children, a link, or a file.
  private func node(for url: URL) -> FileNode {
    let name = url.lastPathComponent
    let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
    if values?.isSymbolicLink == true {
      // A link to a file is a file, as before; anything else is listed as the link it is.
      var isDirectory: ObjCBool = false
      if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue {
        return FileNode(name: name, url: url, kind: .file)
      }
      let destination = (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) ?? ""
      return FileNode(name: name, url: url, kind: .link(destination: destination))
    }
    guard values?.isDirectory == true else {
      return FileNode(name: name, url: url, kind: .file)
    }
    do {
      let children = try entries(of: url).map(node(for:))
      return FileNode(name: name, url: url, kind: .directory, children: children.sorted(by: Self.isOrderedBefore))
    } catch {
      return FileNode(name: name, url: url, kind: .unreadable(reason: error.localizedDescription))
    }
  }

  /// The entries of `directory` the tree shows.
  private func entries(of directory: URL) throws -> [URL] {
    // NOTE: deliberately no `.skipsHiddenFiles` — that option hides EVERY dotfile at the FileManager
    // level regardless of `ignoreRules`, so a custom rule set that doesn't ignore ".git" would still
    // never see it. `ignoreRules` must be the ONLY filter, so callers can choose to show dotfiles.
    try FileManager.default.contentsOfDirectory(
      at: directory, includingPropertiesForKeys: [.isSymbolicLinkKey, .isDirectoryKey], options: []
    )
    .filter { !ignoreRules.isIgnored($0.lastPathComponent) }
  }

  /// Folders, folders that can't be read and links first, then files; each group by name.
  private static func isOrderedBefore(_ lhs: FileNode, _ rhs: FileNode) -> Bool {
    let (left, right) = (isListedWithFolders(lhs.kind), isListedWithFolders(rhs.kind))
    if left != right {
      return left
    }
    return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
  }

  private static func isListedWithFolders(_ kind: FileNode.Kind) -> Bool {
    switch kind {
    case .directory, .link, .unreadable: true
    case .file: false
    }
  }
}
