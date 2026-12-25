import Darwin
import Foundation

/// Finds every checked-out submodule that a `git status` enters, at any depth, and reads its settings the way
/// that status does.
struct GitSubmoduleWalk {
  /// Git runs its status in a submodule with `GIT_DIR=.git`. The same here: a normal lookup would refuse a
  /// submodule that belongs to another account (`safe.directory`), while the status goes in.
  private static let asGitDoes = ["--git-dir=.git"]
  private static let submoduleQuery = ["ls-files", "-s", "-z", "--full-name", "--", ":/"]

  /// Git keeps one process open for each level.
  static let maximumDepth = 20

  let launch: (_ arguments: [String], _ folder: URL) throws -> Data
  /// Real paths. A submodule's settings can lead git back to a folder that it is already in: its status would then
  /// start itself without end.
  private var seen: Set<Data> = []

  init(launch: @escaping (_ arguments: [String], _ folder: URL) throws -> Data) { self.launch = launch }

  /// Hands the settings of each submodule below `directory` to `add`. `globals` go before the command there.
  mutating func visit(_ directory: URL, globals: [String], add: (Data) throws -> Void) throws {
    var pending = [Place(folder: directory, globals: globals, depth: 0)]
    while let place = pending.popLast() { pending += try submodules(of: place, readsSettings: true, add: add) }
  }

  /// Git does not work at all in this repository, so it can't go round there either.
  private struct NoRepository: Error {}

  /// Only looks for submodules that lead back or go too deep. The walk passes over a folder where git does not work at
  /// all: git then says what is wrong. Any other failure stops it, because it could hide a circle behind it.
  mutating func refuseEndless(from directory: URL, globals: [String]) throws {
    var pending = [Place(folder: directory, globals: globals, depth: 0)]
    while let place = pending.popLast() {
      do {
        pending += try submodules(of: place, readsSettings: false) { _ in }
      } catch is NoRepository {}
    }
  }

  private struct Place {
    let folder: URL
    let globals: [String]
    let depth: Int
    /// The real path of a submodule; nil for the folder where the walk starts.
    var realPath: Data?
  }

  /// The checked-out submodules of one repository. Most repositories have none, so that question comes first and is
  /// often the only call.
  private mutating func submodules(of place: Place, readsSettings: Bool, add: (Data) throws -> Void) throws -> [Place] {
    let (folder, globals) = (place.folder, place.globals)
    let listing: Data
    do {
      listing = try launch(globals + Self.submoduleQuery, folder)
    } catch let failure as GitProcessFailure where failure.exitStatus == 128 && place.realPath != nil {
      // Git does not enter a submodule without a repository in it.
      guard try isRepository(folder) else { return [] }
      if !readsSettings { try refuseWorkingRepository(folder, globals: globals) }
      throw failure
    } catch is GitProcessFailure where !readsSettings {
      // Git may still work in a repository whose list can't be read, and a circle could hide there.
      try refuseWorkingRepository(folder, globals: globals)
    }
    if let realPath = place.realPath {
      guard seen.insert(realPath).inserted else { throw GitFolderNotReadable.repeatedSubmodule(folder.path) }
      guard place.depth <= Self.maximumDepth else { throw GitFolderNotReadable.submodulesTooDeep(folder.path) }
      if readsSettings { try add(try launch(globals + GitFolderSettings.query, folder)) }
    }
    let paths = try Self.submodulePaths(from: listing)
    guard !paths.isEmpty else { return [] }
    let answer = try launch(globals + GitCommand.showToplevel(), folder)
    let root = GitOutput.line(answer)
    guard answer.starts(with: Data(root.utf8)), root.hasPrefix("/") else { throw GitFolderNotReadable.submodule(root) }
    var found: [Place] = []
    var listed: Set<Data> = []
    for path in paths {
      guard let submodule = try Self.checkedOut(path, in: root) else { continue }
      guard let real = realpath(submodule.path, nil) else { throw GitFolderNotReadable.submodule(submodule.path) }
      defer { free(real) }
      let realPath = Data(bytes: real, count: strlen(real))
      // A submodule in conflict is listed up to three times.
      if !listed.insert(realPath).inserted { continue }
      found.append(Place(folder: submodule, globals: Self.asGitDoes, depth: place.depth + 1, realPath: realPath))
    }
    return found
  }

  /// Always throws: `NoRepository` only when git itself says that it does not work here (exit 128). A lookup that
  /// failed in another way says nothing about the folder, so it stops the command.
  private func refuseWorkingRepository(_ folder: URL, globals: [String]) throws -> Never {
    do {
      _ = try launch(globals + ["rev-parse", "--git-dir"], folder)
    } catch let failure as GitProcessFailure where failure.exitStatus == 128 {
      throw NoRepository()
    }
    throw GitFolderNotReadable.submodule(folder.path)
  }

  /// Git's own test for a checked-out submodule. Without a repository in it, git does not go in.
  private func isRepository(_ folder: URL) throws -> Bool {
    do {
      _ = try launch(["rev-parse", "--resolve-git-dir", ".git"], folder)
      return true
    } catch let failure as GitProcessFailure where failure.exitStatus == 128 {
      return false
    }
  }

  /// The folder of the submodule, or nil when there is no `.git` in it.
  private static func checkedOut(_ path: Data, in root: String) throws -> URL? {
    let bytes = Data(root.utf8) + Data("/".utf8) + path
    var info = stat()
    let found = (bytes + Data("/.git\0".utf8)).withUnsafeBytes { lstat($0.bindMemory(to: CChar.self).baseAddress!, &info) }
    if found != 0 {
      // EILSEQ: the disk can't hold such a name.
      if [ENOENT, ENOTDIR, EILSEQ].contains(errno) { return nil }
      throw GitFolderNotReadable.submodule(String(decoding: bytes, as: UTF8.self))
    }
    guard let folder = String(data: bytes, encoding: .utf8) else {
      throw GitFolderNotReadable.submodule(String(decoding: bytes, as: UTF8.self))
    }
    return URL(fileURLWithPath: folder, isDirectory: true)
  }

  /// The submodule paths in the output of `submoduleQuery`, relative to the repository's root.
  /// Throws when the output is cut short: a submodule could be missing from it.
  static func submodulePaths(from output: Data) throws -> [Data] {
    guard output.isEmpty || output.last == 0 else { throw GitFolderNotReadable.incompleteAnswer }
    return try output.dropLast().split(separator: 0, omittingEmptySubsequences: output.isEmpty).compactMap { record in
      // "<mode> <object> <stage>\t<path>", with a mode of six digits.
      guard let tab = record.firstIndex(of: UInt8(ascii: "\t")), record.index(after: tab) < record.endIndex,
        case let head = record[..<tab].split(separator: UInt8(ascii: " "), omittingEmptySubsequences: false),
        head.count == 3, head[0].count == 6, head[0].allSatisfy({ (0x30...0x37).contains($0) })
      else { throw GitFolderNotReadable.incompleteAnswer }
      return record.starts(with: Data("160000 ".utf8)) ? Data(record[record.index(after: tab)...]) : nil
    }
  }
}
