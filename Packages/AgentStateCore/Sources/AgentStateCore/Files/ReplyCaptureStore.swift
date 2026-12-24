import Darwin
import Foundation

/// The whole replies the hook helper keeps for the app (`agents/<id>/replies/`, plan §3.7, R-C1b). A Claude
/// `Stop` line holds 1 KB of its reply, and the other source of the whole reply — the transcript's turn — never
/// comes while background agents or teammates keep Claude from writing `turn_duration`. So the helper keeps the
/// reply a rotation may need (`keep`) and names its file on the `Stop` line, and the app takes it — reads it,
/// then removes it — when it reads that line (`take`).
///
/// One file per reply, `<generation>-<token>.reply`, mode 0600, in the agent's own 0700 folder. The app makes
/// that folder; the helper writes only into one that is there, a real folder, this user's alone. The token is 32
/// random hex digits: two replies never share a name, and no other agent can name one. A reply is written under
/// a temporary name and moved into place, never over a file, so a reader sees it whole or not at all. It is not
/// flushed to the drive: the hook has 200 ms, and a reply lost to a power cut only sends its reader back to the
/// transcript. Every step goes through the folder's own descriptor, and a link is never followed.
///
/// Bounded: no reply over `maximumBytes`, and at most `maximumFiles` files in a folder — before it writes, the
/// helper removes the oldest. The app removes a file when it takes it, a generation's leftovers when its pane
/// goes, and at launch every one older than `leftoverSeconds`.
public struct ReplyCaptureStore: Sendable, Equatable {
  /// The largest reply kept: ten times the handoff a kickoff holds inline (24 KB; a longer one goes by its saved
  /// file), well under the 1 MB of stdin the hook reads. A longer reply is not kept: its `Stop` line holds its
  /// first 1 KB, as before.
  public static let maximumBytes = 256 * 1024
  /// At most this many kept replies in one agent's folder, the ones being written included.
  public static let maximumFiles = 8
  /// A folder with more entries than this is not as Corc left it: nothing is kept there.
  static let entryLimit = 256
  public static let tokenLength = 32
  static let fileSuffix = ".reply"
  /// At launch, a kept reply older than this has no reader coming: the app takes a reply within seconds of its
  /// `Stop` (that `Stop`'s own 10 s wait included).
  public static let leftoverSeconds: TimeInterval = 600

  public let folder: URL

  public init(layout: AgentDataLayout, agent: AgentID) {
    folder = layout.repliesFolder(agent)
  }

  // MARK: The helper's side

  /// Keeps `reply` whole and returns the token its `Stop` line names. nil when it is not kept: empty, over
  /// `maximumBytes`, no folder to keep it in, or any error — the line then holds the reply's first 1 KB only.
  public func keep(_ reply: Data, generation: Generation, token: String = ReplyCaptureStore.makeToken()) -> String? {
    guard !reply.isEmpty, reply.count <= Self.maximumBytes, Self.isToken(token), let folder = openFolder() else {
      return nil
    }
    defer { close(folder) }
    guard makeRoom(in: folder) else { return nil }
    let temporary = PrivateFiles.temporaryPrefix + token
    let descriptor = openat(
      folder, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, PrivateFiles.fileMode)
    guard descriptor >= 0 else { return nil }
    // The process umask can only narrow the mode; set it outright.
    let isWritten = fchmod(descriptor, PrivateFiles.fileMode) == 0
      && (try? PrivateFiles.writeAll(reply, to: descriptor, at: 0, path: temporary)) != nil
    close(descriptor)
    guard isWritten,
      renameatx_np(folder, temporary, folder, Self.fileName(generation, token), UInt32(RENAME_EXCL)) == 0
    else {
      unlinkat(folder, temporary, 0)
      return nil
    }
    return token
  }

  /// Leaves room for one more file: with `maximumFiles` or more there, the oldest go first. A reply the app has
  /// not taken by then has no reader coming. False when the folder can't be listed.
  private func makeRoom(in folder: Int32) -> Bool {
    guard let kept = Self.keptNames(in: folder) else { return false }
    guard kept.count >= Self.maximumFiles else { return true }
    let oldestFirst = kept.map { (name: $0, at: Self.modified($0, in: folder) ?? .distantPast) }
      .sorted { ($0.at, $0.name) < ($1.at, $1.name) }
    for file in oldestFirst.prefix(kept.count - Self.maximumFiles + 1) { unlinkat(folder, file.name, 0) }
    return true
  }

  // MARK: The app's side

  /// The kept reply `token` names, read whole and then removed — also when it can't be used: it is read once.
  /// nil when it is not there, not a plain 0600 file of this user's, empty, over `maximumBytes`, or not read
  /// to its end. Call it off the main thread: it reads a file.
  public func take(_ token: String, generation: Generation) -> Data? {
    guard Self.isToken(token), let folder = openFolder() else { return nil }
    defer { close(folder) }
    let name = Self.fileName(generation, token)
    defer { unlinkat(folder, name, 0) }
    // O_NONBLOCK: a pipe put at the name fails or reads nothing, it never blocks the open.
    let descriptor = openat(folder, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0)
    guard descriptor >= 0 else { return nil }
    defer { close(descriptor) }
    var info = stat()
    guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
      info.st_mode & 0o777 == PrivateFiles.fileMode, info.st_uid == geteuid(), info.st_size > 0,
      info.st_size <= off_t(Self.maximumBytes)
    else { return nil }
    let size = Int(info.st_size)
    guard let data = try? PrivateFiles.readBytes(descriptor, from: 0, count: size, path: name), data.count == size
    else { return nil }
    return data
  }

  /// `generation`'s pane is gone: no reader is coming for what it left.
  public func removeAll(of generation: Generation) {
    guard let folder = openFolder() else { return }
    defer { close(folder) }
    let prefix = "\(generation)-"
    for name in Self.keptNames(in: folder) ?? [] where name.hasPrefix(prefix) { unlinkat(folder, name, 0) }
  }

  /// Removes every kept reply older than `leftoverSeconds`, a half-written one included.
  public func removeLeftovers(now: Date = Date()) {
    guard let folder = openFolder() else { return }
    defer { close(folder) }
    for name in Self.keptNames(in: folder) ?? [] {
      guard let at = Self.modified(name, in: folder), now.timeIntervalSince(at) > Self.leftoverSeconds else { continue }
      unlinkat(folder, name, 0)
    }
  }

  /// At launch: every agent's leftovers go (`removeLeftovers`). A younger file may be another Corc's, a
  /// moment before it takes it. Call it off the main thread.
  public static func removeLeftovers(in layout: AgentDataLayout, now: Date = Date()) {
    let agents = (try? FileManager.default.contentsOfDirectory(atPath: layout.agentsFolder.path)) ?? []
    for agent in agents.compactMap(AgentID.init) {
      ReplyCaptureStore(layout: layout, agent: agent).removeLeftovers(now: now)
    }
  }

  // MARK: Names

  /// 32 random hex digits (128 bits from the system's generator).
  public static func makeToken() -> String {
    var generator = SystemRandomNumberGenerator()
    return (0..<2).map { _ in String(format: "%016llx", generator.next() as UInt64) }.joined()
  }

  /// Exactly `tokenLength` lowercase hex digits: a token is part of a file name, and nothing else may be.
  public static func isToken(_ text: String) -> Bool {
    text.utf8.count == tokenLength && text.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
  }

  static func fileName(_ generation: Generation, _ token: String) -> String {
    "\(generation)-\(token)\(fileSuffix)"
  }

  /// A kept reply's name, or the temporary name of one being written. Nothing else in the folder is touched.
  static func isKeptName(_ name: String) -> Bool {
    if name.hasPrefix(PrivateFiles.temporaryPrefix) {
      return isToken(String(name.dropFirst(PrivateFiles.temporaryPrefix.count)))
    }
    guard name.hasSuffix(fileSuffix) else { return false }
    let parts = name.dropLast(fileSuffix.count).split(separator: "-", omittingEmptySubsequences: false)
    guard parts.count == 2, !parts[0].isEmpty, parts[0].utf8.allSatisfy({ (0x30...0x39).contains($0) }) else {
      return false
    }
    return isToken(String(parts[1]))
  }

  // MARK: The folder

  /// The folder, opened as itself: a real folder (a link is refused), this user's, closed to everyone else.
  private func openFolder() -> Int32? {
    let descriptor = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard descriptor >= 0 else { return nil }
    var info = stat()
    guard fstat(descriptor, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else {
      close(descriptor)
      return nil
    }
    return descriptor
  }

  /// The kept replies' names in `folder`; nil when it can't be listed or holds more than `entryLimit` entries.
  private static func keptNames(in folder: Int32) -> [String]? {
    let copy = dup(folder)
    guard copy >= 0 else { return nil }
    guard let stream = fdopendir(copy) else {
      close(copy)
      return nil
    }
    defer { closedir(stream) }
    rewinddir(stream)
    var names: [String] = []
    var entries = 0
    while let entry = readdir(stream) {
      entries += 1
      guard entries <= entryLimit + 2 else { return nil }  // "." and ".."
      let name = withUnsafePointer(to: &entry.pointee.d_name) { pointer in
        pointer.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) }
      }
      if isKeptName(name) { names.append(name) }
    }
    return names
  }

  /// When `name` in `folder` was last written; a link is not followed.
  private static func modified(_ name: String, in folder: Int32) -> Date? {
    var info = stat()
    guard fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { return nil }
    return Date(
      timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec) + TimeInterval(info.st_mtimespec.tv_nsec) / 1e9)
  }
}
