import Darwin
import Foundation
import PlaybookCore

/// One starter in the Add Starter Playbooks sheet (plan §3.11, §4).
public struct StarterPlaybookOption: Equatable, Sendable {
  public let id: String
  public let name: String
  public let role: String
  /// `<project>/.commandos/playbooks/<id>/`.
  public let folder: URL
  /// Something is already at that path, so this starter is never added there.
  public let isAlreadyThere: Bool
}

public enum StarterPlaybookError: Error, Equatable, Sendable, CustomStringConvertible {
  case unknownStarter(String)
  /// `.commandos` or `.commandos/playbooks` is a link or not a folder: a write would land elsewhere.
  case notAPlaybooksFolder(String)
  case writeFailed(String, Int32)

  public var description: String {
    switch self {
    case .unknownStarter(let id): "There is no starter playbook named \(id.prefix(40))."
    case .notAPlaybooksFolder(let path): "\(path) is a link or not a folder, so no starter was added."
    case .writeFailed(let path, let code): "Could not write \(path): \(String(cString: strerror(code)))."
    }
  }
}

/// Add Starter Playbooks… (plan §3.11, O9): writes the chosen starters' folders into the project and
/// NEVER overwrites. A folder that is already there — a starter added before, or Chase's own
/// playbook with that name — is skipped as it is: the folder is made exclusively (`mkdir`, EEXIST =
/// skip) and the file is created exclusively (`O_EXCL`). Added playbooks start Off (D11): state is
/// never in the file.
public enum StarterPlaybookWriter {
  public static func options(for project: URL, starters: [StarterPlaybook]) throws -> [StarterPlaybookOption] {
    try starters.map { starter in
      let definition = try PlaybookParser.parse(id: starter.id, contents: starter.contents)
      let folder = playbooksFolder(of: project).appendingPathComponent(starter.id, isDirectory: true)
      var info = stat()
      return StarterPlaybookOption(
        id: starter.id, name: definition.name, role: definition.role, folder: folder,
        isAlreadyThere: lstat(folder.path, &info) == 0)
    }
  }

  /// Returns the folders added, in `ids` order. A starter whose folder is there is skipped.
  public static func add(_ ids: [String], starters: [StarterPlaybook], to project: URL) throws -> [URL] {
    let chosen = try ids.map { id in
      guard let starter = starters.first(where: { $0.id == id }) else { throw StarterPlaybookError.unknownStarter(id) }
      return starter
    }
    guard !chosen.isEmpty else { return [] }
    let playbooks = playbooksFolder(of: project)
    try makeRealFolder(playbooks.deletingLastPathComponent())
    try makeRealFolder(playbooks)
    // The scanner's rule: the playbooks folder must be the project's own, reached through no link.
    guard let real = realPath(playbooks.path), let realProject = realPath(project.path),
      real == realProject + "/" + PlaybookFolderReader.playbooksPath
    else { throw StarterPlaybookError.notAPlaybooksFolder(playbooks.path) }
    var added: [URL] = []
    for starter in chosen {
      let folder = playbooks.appendingPathComponent(starter.id, isDirectory: true)
      guard mkdir(folder.path, folderMode) == 0 else {
        if errno == EEXIST { continue }
        throw StarterPlaybookError.writeFailed(folder.path, errno)
      }
      do {
        try createFile(folder.appendingPathComponent(PlaybookParser.fileName), contents: starter.contents)
      } catch {
        rmdir(folder.path)
        throw error
      }
      added.append(folder)
    }
    return added
  }

  static let folderMode: mode_t = 0o755
  static let fileMode: mode_t = 0o644

  static func playbooksFolder(of project: URL) -> URL {
    project.appendingPathComponent(PlaybookFolderReader.playbooksPath, isDirectory: true)
  }

  /// Makes the folder, or accepts one that is there as a real folder (never a link).
  private static func makeRealFolder(_ folder: URL) throws {
    if mkdir(folder.path, folderMode) == 0 { return }
    guard errno == EEXIST else { throw StarterPlaybookError.writeFailed(folder.path, errno) }
    var info = stat()
    guard lstat(folder.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
      throw StarterPlaybookError.notAPlaybooksFolder(folder.path)
    }
  }

  /// A new file only: an existing file (or a link) at the path is an error, never replaced. A file it
  /// made but could not fill is removed (O_EXCL proves it made it).
  private static func createFile(_ url: URL, contents: Data) throws {
    let descriptor = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, fileMode)
    guard descriptor >= 0 else { throw StarterPlaybookError.writeFailed(url.path, errno) }
    let written = contents.withUnsafeBytes { raw in raw.baseAddress.map { write(descriptor, $0, raw.count) } ?? 0 }
    let failure = errno
    close(descriptor)
    guard written == contents.count else {
      unlink(url.path)
      throw StarterPlaybookError.writeFailed(url.path, failure)
    }
  }

  private static func realPath(_ path: String) -> String? {
    guard let real = realpath(path, nil) else { return nil }
    defer { free(real) }
    return String(cString: real)
  }
}
