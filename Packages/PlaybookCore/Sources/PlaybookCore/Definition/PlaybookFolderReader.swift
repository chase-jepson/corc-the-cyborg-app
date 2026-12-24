import Darwin
import Foundation

/// A reference file beside `PLAYBOOK.md`: pasted into the prompt under its name (plan §3.2).
public struct ReferenceFile: Equatable, Sendable {
  public let name: String
  public let text: String

  public init(name: String, text: String) {
    self.name = name
    self.text = text
  }
}

/// Why a playbook folder's files cannot go into a prompt. Each is a plain reason the run fails with.
public enum PlaybookFolderError: Error, Equatable, Sendable, CustomStringConvertible {
  /// The playbook folder is missing, is a link, or is not a folder.
  case folderNotADirectory
  /// The playbook folder's real path is not `<project>/.commandos/playbooks/<id>`: a linked
  /// `.commandos` or `playbooks` folder moved it, outside the project or into another folder in it.
  case folderRedirected
  case missingPlaybookFile
  case link(String)
  /// A folder, pipe, socket or device.
  case notRegularFile(String)
  /// A regular file that is also another file elsewhere (a hard link).
  case hardLinked(String)
  /// The opened file's real path is not inside the playbook folder.
  case outsideFolder(String)
  /// The file changed between the check and the open.
  case changedWhileReading(String)
  case notUTF8(String)
  /// "reference files" (256 KB in total) or `PLAYBOOK.md` (the prompt limit).
  case tooLarge(String)
  /// A name with a control character (a line break would reshape the prompt).
  case unusualName(String)
  case unreadable(String)

  public var description: String {
    switch self {
    case .folderNotADirectory: "The playbook folder is missing, is a link, or is not a folder."
    case .folderRedirected: "The playbook folder is a link to somewhere other than .commandos/playbooks in the project."
    case .missingPlaybookFile: "The playbook folder has no \(PlaybookParser.fileName)."
    case .link(let name): "\(name) is a link. Reference files must be regular files."
    case .notRegularFile(let name): "\(name) is not a regular file."
    case .hardLinked(let name): "\(name) is a hard link to another file."
    case .outsideFolder(let name): "\(name) resolves outside the playbook folder."
    case .changedWhileReading(let name): "\(name) changed while it was being read."
    case .notUTF8(let name): "\(name) is not UTF-8 text."
    case .tooLarge(let subject) where subject == PlaybookParser.fileName:
      "\(subject) is larger than \(PlaybookFolderReader.playbookFileByteLimit / 1024) KB."
    case .tooLarge: "The reference files are larger than \(PlaybookFolderReader.referenceFilesByteLimit / 1024) KB in total."
    case .unusualName(let name): "\(name.debugDescription) has a control character in its name."
    case .unreadable(let name): "\(name) could not be read."
    }
  }
}

/// Reads a playbook folder for a run (plan §3.2, A10): `PLAYBOOK.md` and the reference files beside
/// it. Every file must be a regular file (`lstat`, opened with `O_NOFOLLOW`, no hard links) whose real
/// path is inside the folder, UTF-8 text, and the reference files 256 KB in total. Hidden entries
/// (`.DS_Store`, a planted `.env`) are never opened. The folder is `<project>/.commandos/playbooks/<id>`
/// and its real path must be exactly that, so a committed `.commandos` link reads nothing — not a
/// folder elsewhere, and not a git-ignored folder inside the project.
public struct PlaybookFolderReader: Sendable {
  public static let referenceFilesByteLimit = 256 * 1024
  /// `PLAYBOOK.md` can never be bigger than the whole prompt.
  public static let playbookFileByteLimit = AuditPrompt.byteLimit
  private static let readChunk = 64 * 1024

  /// The real path of an open file descriptor. Injected in tests to simulate a swap between the
  /// checks and the open.
  private let resolvePath: @Sendable (Int32) -> String?

  public init() {
    self.init(resolvePath: Self.pathOfOpenFile)
  }

  init(resolvePath: @escaping @Sendable (Int32) -> String?) {
    self.resolvePath = resolvePath
  }

  /// Where playbooks live in a project (plan §3.1).
  public static let playbooksPath = ".commandos/playbooks"

  public static func folder(id: String, project: URL) -> URL {
    project.appendingPathComponent(playbooksPath).appendingPathComponent(id)
  }

  public func playbookFile(id: String, project: URL) throws -> Data {
    let folder = Self.folder(id: id, project: project)
    let realFolder = try realPath(ofFolder: folder, id: id, project: project)
    let name = PlaybookParser.fileName
    var info = stat()
    guard lstat(folder.appendingPathComponent(name).path, &info) == 0 else {
      throw errno == ENOENT ? PlaybookFolderError.missingPlaybookFile : .unreadable(name)
    }
    return try read(name, in: folder, realFolder: realFolder, limit: Self.playbookFileByteLimit, subject: name)
  }

  /// The reference files, sorted by name.
  public func referenceFiles(id: String, project: URL) throws -> [ReferenceFile] {
    let folder = Self.folder(id: id, project: project)
    let realFolder = try realPath(ofFolder: folder, id: id, project: project)
    let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
      .filter { $0 != PlaybookParser.fileName && !$0.hasPrefix(".") }
      .sorted()
    var remaining = Self.referenceFilesByteLimit
    var files: [ReferenceFile] = []
    for name in names {
      // A line break of any kind in a name would reshape its prompt heading.
      guard !PlainText.breaksLine(name) else {
        throw PlaybookFolderError.unusualName(name)
      }
      let data = try read(name, in: folder, realFolder: realFolder, limit: remaining, subject: "reference files")
      let text = String(decoding: data, as: UTF8.self)
      guard Array(text.utf8) == Array(data) else { throw PlaybookFolderError.notUTF8(name) }
      remaining -= data.count
      files.append(ReferenceFile(name: name, text: text))
    }
    return files
  }

  // MARK: Checks

  private func realPath(ofFolder folder: URL, id: String, project: URL) throws -> String {
    var info = stat()
    guard lstat(folder.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, let real = Self.realPath(folder.path)
    else { throw PlaybookFolderError.folderNotADirectory }
    guard let realProject = Self.realPath(project.path), real == "\(realProject)/\(Self.playbooksPath)/\(id)" else {
      throw PlaybookFolderError.folderRedirected
    }
    return real
  }

  private static func realPath(_ path: String) -> String? {
    guard let real = realpath(path, nil) else { return nil }
    defer { free(real) }
    return String(cString: real)
  }

  /// One entry of the folder, read only when it is a regular, singly linked file inside the folder,
  /// and only up to `limit` bytes.
  private func read(_ name: String, in folder: URL, realFolder: String, limit: Int, subject: String) throws -> Data {
    let path = folder.appendingPathComponent(name).path
    var info = stat()
    guard lstat(path, &info) == 0 else { throw PlaybookFolderError.unreadable(name) }
    switch info.st_mode & S_IFMT {
    case S_IFLNK: throw PlaybookFolderError.link(name)
    case S_IFREG: break
    default: throw PlaybookFolderError.notRegularFile(name)
    }
    guard info.st_nlink == 1 else { throw PlaybookFolderError.hardLinked(name) }

    let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard descriptor >= 0 else { throw errno == ELOOP ? PlaybookFolderError.link(name) : .unreadable(name) }
    defer { close(descriptor) }
    var opened = stat()
    guard fstat(descriptor, &opened) == 0, opened.st_dev == info.st_dev, opened.st_ino == info.st_ino,
      opened.st_mode & S_IFMT == S_IFREG, opened.st_nlink == 1
    else { throw PlaybookFolderError.changedWhileReading(name) }
    guard let real = resolvePath(descriptor), real.hasPrefix(realFolder + "/") else {
      throw PlaybookFolderError.outsideFolder(name)
    }
    return try readAll(descriptor, name: name, limit: limit, subject: subject)
  }

  private func readAll(_ descriptor: Int32, name: String, limit: Int, subject: String) throws -> Data {
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: Self.readChunk)
    while true {
      let count = Darwin.read(descriptor, &buffer, buffer.count)
      if count < 0, errno == EINTR { continue }
      guard count >= 0 else { throw PlaybookFolderError.unreadable(name) }
      guard count > 0 else { return data }
      data.append(contentsOf: buffer[..<count])
      guard data.count <= limit else { throw PlaybookFolderError.tooLarge(subject) }
    }
  }

  private static func pathOfOpenFile(_ descriptor: Int32) -> String? {
    var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
    guard fcntl(descriptor, F_GETPATH, &buffer) != -1 else { return nil }
    return buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
  }
}
