import Foundation

/// The saved limit waits' file, `limit-waits.json` in Corc's data folder (#86 I8): owner-only (0600), written whole through a
/// temporary file and a rename, so a crash never leaves half a file. Reading fails closed: a missing, unreadable, corrupt or
/// too-large file, or one from a newer build, loads as no waits and never throws or crashes. A newer build's file is not written over.
/// A load sweeps the temporary files a crash left, and drops a wait whose times
/// don't fit (`isConsistent`): a check, never a clamp.
public struct LimitWatchWaitStore: Sendable {
  public static let fileName = "limit-waits.json"
  static let schemaVersion = 2
  /// A file larger than this is not read or written.
  static let maximumBytes = 1 << 20
  static let tempPrefix = ".limit-waits-"
  static let tempSuffix = ".tmp"

  /// What a load found.
  public struct Loaded: Sendable, Equatable {
    public let waits: LimitWatchWaits
    /// Why a file that was there gave no waits; nil when it was read, or when there was none.
    public let problem: String?
    /// False for a newer build's file: this build never writes over it.
    public let mayOverwrite: Bool
  }

  public enum Problem: Error, Equatable, CustomStringConvertible {
    case posix(String, Int32)
    case tooLarge

    public var description: String {
      switch self {
      case .posix(let call, let code): "\(call): \(String(cString: strerror(code)))"
      case .tooLarge: "larger than \(LimitWatchWaitStore.maximumBytes) bytes"
      }
    }
  }

  private struct EnvelopeV1: Codable {
    let schemaVersion: Int
    let waits: [LimitWatchSavedWait]
  }

  private struct EnvelopeV2: Codable {
    let schemaVersion: Int
    let waits: [LimitWatchSavedWait]
    let spentResets: Set<LimitWatchSpentReset>
  }

  private struct Version: Codable {
    let schemaVersion: Int
  }

  public let folder: URL

  public init(folder: URL) {
    self.folder = folder
  }

  public var fileURL: URL { folder.appendingPathComponent(Self.fileName) }

  public func load(now: Date) -> Loaded {
    sweepTemporaryFiles()
    var info = stat()
    guard lstat(fileURL.path, &info) == 0 else {
      let problem = errno == ENOENT ? nil : Problem.posix("lstat", errno).description
      return Loaded(waits: LimitWatchWaits(now: now), problem: problem, mayOverwrite: true)
    }
    guard info.st_mode & S_IFMT == S_IFREG else { return empty("not a regular file", now: now) }
    guard info.st_size <= Self.maximumBytes else { return empty("larger than \(Self.maximumBytes) bytes", now: now) }
    guard let data = FileManager.default.contents(atPath: fileURL.path) else { return empty("unreadable", now: now) }
    let decoder = JSONDecoder()
    guard let version = try? decoder.decode(Version.self, from: data) else { return empty("not a waits file", now: now) }
    guard version.schemaVersion <= Self.schemaVersion else {
      return Loaded(
        waits: LimitWatchWaits(now: now), problem: "written by a newer Corc (schema \(version.schemaVersion))", mayOverwrite: false)
    }
    do {
      let waits: [LimitWatchSavedWait]
      let spent: Set<LimitWatchSpentReset>
      switch version.schemaVersion {
      case 1:
        waits = try decoder.decode(EnvelopeV1.self, from: data).waits
        spent = []
      case 2:
        let envelope = try decoder.decode(EnvelopeV2.self, from: data)
        waits = envelope.waits
        spent = envelope.spentResets
        guard spent.allSatisfy({ LimitWatchSpentReset(conversation: $0.conversation, key: $0.key) != nil }) else {
          return empty("corrupt", now: now, mayOverwrite: false)
        }
      default:
        return empty("unsupported schema", now: now)
      }
      let consistent = waits.filter { Self.isConsistent($0, now: now) }
      let problem = consistent.count == waits.count ? nil : "\(waits.count - consistent.count) wait(s) with times that don't fit"
      return Loaded(waits: LimitWatchWaits(consistent, spentResets: spent, now: now), problem: problem, mayOverwrite: true)
    } catch {
      return empty("corrupt", now: now, mayOverwrite: version.schemaVersion != 2)
    }
  }

  /// Writes `waits` whole: a new 0600 file beside it, flushed, then renamed over it.
  public func save(_ waits: LimitWatchWaits) throws {
    let data = try waits.spentResets.isEmpty
      ? JSONEncoder().encode(EnvelopeV1(schemaVersion: 1, waits: waits.entries))
      : JSONEncoder().encode(EnvelopeV2(schemaVersion: 2, waits: waits.entries, spentResets: waits.spentResets))
    guard data.count <= Self.maximumBytes else { throw Problem.tooLarge }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let temp = folder.appendingPathComponent(Self.tempPrefix + UUID().uuidString + Self.tempSuffix).path
    let file = open(temp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard file >= 0 else { throw Problem.posix("open", errno) }
    var isDone = false
    defer {
      close(file)
      if !isDone { unlink(temp) }
    }
    try data.withUnsafeBytes { raw in
      var offset = 0
      while offset < raw.count {
        let wrote = write(file, raw.baseAddress?.advanced(by: offset), raw.count - offset)
        if wrote < 0 {
          if errno == EINTR { continue }
          throw Problem.posix("write", errno)
        }
        offset += wrote
      }
    }
    guard fchmod(file, 0o600) == 0 else { throw Problem.posix("fchmod", errno) }
    guard fsync(file) == 0 else { throw Problem.posix("fsync", errno) }
    guard rename(temp, fileURL.path) == 0 else { throw Problem.posix("rename", errno) }
    isDone = true
  }

  /// A saved wait whose times fit: saved no later than now, and its first busy look no later than its save. A clock that went back while
  /// Corc was down, or a hand-edited file, fails it (review NIT-3).
  static func isConsistent(_ saved: LimitWatchSavedWait, now: Date) -> Bool {
    guard saved.savedAt <= now else { return false }
    return saved.wait.pending.firstDueLook.map { $0 <= saved.savedAt } ?? true
  }

  /// Removes the temporary files a crash left beside the file (`tempPrefix`…`tempSuffix`, regular files only).
  private func sweepTemporaryFiles() {
    guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return }
    for name in names where name.hasPrefix(Self.tempPrefix) && name.hasSuffix(Self.tempSuffix) {
      let path = folder.appendingPathComponent(name).path
      var info = stat()
      guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { continue }
      unlink(path)
    }
  }

  private func empty(_ problem: String, now: Date, mayOverwrite: Bool = true) -> Loaded {
    Loaded(waits: LimitWatchWaits(now: now), problem: problem, mayOverwrite: mayOverwrite)
  }
}
