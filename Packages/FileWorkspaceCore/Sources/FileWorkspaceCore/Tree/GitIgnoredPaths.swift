import Foundation

/// Asks Git for its actual exclude decisions, including nested .gitignore files and tracked-file
/// exceptions. Git is read-only here. A folder without a repository has no Git dimming.
enum GitIgnoredPaths {
  static func find(in root: URL, nodes: FileNode) -> Set<URL> {
    var candidates: [URL] = []
    var nestedRepositories: [FileNode] = []
    func collect(_ node: FileNode) {
      for child in node.children {
        candidates.append(child.url)
        if child.kind == .directory,
          FileManager.default.fileExists(atPath: child.url.appendingPathComponent(".git").path)
        {
          nestedRepositories.append(child)
        } else {
          collect(child)
        }
      }
    }
    collect(nodes)

    var ignored = query(in: root, urls: candidates)
    // Git rejects paths within a populated submodule. Ask each nested repository separately, so one
    // such path cannot erase the outer repository's ignore decisions. An outer ignore of an untracked
    // nested repository covers every file inside it regardless of the inner repository's rules.
    func descendants(_ node: FileNode) -> [URL] {
      node.children.flatMap { [$0.url.standardizedFileURL] + descendants($0) }
    }
    for nested in nestedRepositories {
      if ignored.contains(nested.url.standardizedFileURL) {
        ignored.formUnion(descendants(nested))
      } else {
        ignored.formUnion(find(in: nested.url, nodes: nested))
      }
    }
    return ignored
  }

  private static func query(in root: URL, urls: [URL]) -> Set<URL> {
    guard !urls.isEmpty, isWorktree(root) else { return [] }
    let rootPath = root.standardizedFileURL.path
    let relative = urls.compactMap { url -> String? in
      let path = url.standardizedFileURL.path
      guard path.hasPrefix(rootPath + "/") else { return nil }
      return String(path.dropFirst(rootPath.count + 1))
    }
    guard !relative.isEmpty else { return [] }

    // A regular file is stdin: Git can exit early on an error without leaving a writer on a broken
    // pipe. Restrict its permissions because filenames may themselves be sensitive.
    let inputURL = FileManager.default.temporaryDirectory.appendingPathComponent("corc-ignore-\(UUID().uuidString)")
    let bytes = Data((relative.joined(separator: "\0") + "\0").utf8)
    guard FileManager.default.createFile(
      atPath: inputURL.path, contents: bytes, attributes: [.posixPermissions: 0o600])
    else { return Set(urls) }
    defer { try? FileManager.default.removeItem(at: inputURL) }
    guard let input = try? FileHandle(forReadingFrom: inputURL) else { return Set(urls) }
    defer { try? input.close() }

    let output = Pipe()
    let git = Process()
    git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    git.environment = safeEnvironment
    git.arguments = safeArguments(root) + ["check-ignore", "-z", "--stdin"]
    git.standardInput = input
    git.standardOutput = output
    git.standardError = FileHandle.nullDevice
    guard (try? git.run()) != nil else { return Set(urls) }
    let data = output.fileHandleForReading.readDataToEndOfFile()
    git.waitUntilExit()
    // A Git error fails closed for content search. The tree stays usable and explains its dimming.
    guard git.terminationStatus == 0 || git.terminationStatus == 1 else { return Set(urls) }
    return Set(data.split(separator: 0).compactMap { part in
      guard let path = String(data: Data(part), encoding: .utf8) else { return nil }
      return root.appendingPathComponent(path).standardizedFileURL
    })
  }

  /// No file monitor and no fetch of a missing object: both could start a program that the folder's own Git
  /// settings name. A Git older than 2.45 doesn't know the first variable, so the second blocks every way to connect.
  private static func safeArguments(_ root: URL) -> [String] { ["-C", root.path, "-c", "core.fsmonitor=false"] }
  static var safeEnvironment: [String: String] {
    ProcessInfo.processInfo.environment.merging(["GIT_NO_LAZY_FETCH": "1", "GIT_ALLOW_PROTOCOL": "none"]) { _, new in new }
  }

  private static func isWorktree(_ root: URL) -> Bool {
    let git = Process()
    git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    git.environment = safeEnvironment
    git.arguments = safeArguments(root) + ["rev-parse", "--is-inside-work-tree"]
    git.standardOutput = FileHandle.nullDevice
    git.standardError = FileHandle.nullDevice
    guard (try? git.run()) != nil else { return false }
    git.waitUntilExit()
    return git.terminationStatus == 0
  }
}

extension FileNode {
  func markingGitIgnored(_ ignored: Set<URL>) -> FileNode {
    FileNode(
      name: name, url: url, kind: kind, children: children.map { $0.markingGitIgnored(ignored) },
      isGitIgnored: ignored.contains(url.standardizedFileURL))
  }
}
