import Darwin
import Foundation
import os

/// Puts new bytes in place of a file's the way an atomic write does — a new file beside it, renamed
/// over it, so a failed save never leaves half a file — and keeps what the file carries besides its
/// bytes: its permissions and its extended attributes (Finder tags, a text encoding, a quarantine
/// flag). `Data.write(to:options: .atomic)` kept the permissions and dropped every extended attribute.
/// It also puts a new file where none is (`create`), the same safe way.
struct FileReplacement: Sendable {
  /// Writes one extended attribute to the new file, open as `descriptor`: 0, or the error number.
  var setAttribute: @Sendable (_ descriptor: Int32, _ name: String, _ value: [UInt8]) -> Int32 = {
    descriptor, name, value in
    fsetxattr(descriptor, name, value, value.count, 0, 0) == 0 ? 0 : errno
  }

  /// Flushes the new file, open as `descriptor`, to disk: 0, or the error number. Plain `fsync`, as
  /// `Data.write(.atomic)` does (not `F_FULLFSYNC`).
  var sync: @Sendable (_ descriptor: Int32) -> Int32 = { descriptor in
    fsync(descriptor) == 0 ? 0 : errno
  }

  /// Renames `from` to `to` only where nothing is at `to`: 0, or the error number — `EEXIST` when
  /// something is, `ENOTSUP` on a volume that can't (exFAT).
  var renameExclusive: @Sendable (_ from: String, _ to: String) -> Int32 = { from, to in
    renamex_np(from, to, UInt32(RENAME_EXCL)) == 0 ? 0 : errno
  }

  /// Renames `from` over the empty file claimed at `to` (`placeExclusively`): 0, or the error number.
  var renameOverClaim: @Sendable (_ from: String, _ to: String) -> Int32 = { from, to in
    rename(from, to) == 0 ? 0 : errno
  }

  /// An extended attribute of `file` that the new file could not keep: its name and why, never its
  /// value. The save goes on without it.
  var dropped: @Sendable (_ name: String, _ file: URL, _ code: Int32) -> Void = { name, file, code in
    FileReplacement.log.error(
      "A save dropped the extended attribute \(name, privacy: .public) of \(file.path): \(String(cString: strerror(code)), privacy: .public)"
    )
  }

  private static let log = Logger(subsystem: "dev.commandos.app", category: "files")

  /// Replaces the file at `target` with `bytes`. `target` is the file itself, not a link to it: the
  /// caller resolves links. The new file starts readable by its owner only and gets the old one's
  /// permissions last, so the new bytes are never open to more readers than the old ones were. It is
  /// flushed before the rename: a rename can reach the disk before unflushed data, so a panic or power
  /// loss right after a save could leave the name on an empty file, with the old text gone.
  func replace(_ target: URL, with bytes: [UInt8]) throws {
    var original = stat()
    guard stat(target.path, &original) == 0 else { throw Self.error(errno, writing: target) }
    _ = try writeBeside(target, bytes, mode: S_IRUSR | S_IWUSR) { descriptor in
      copyAttributes(of: target, to: descriptor)
      // Last: a read-only mode would refuse the attributes.
      guard fchmod(descriptor, original.st_mode & 0o7777) == 0 else { throw Self.error(errno, writing: target) }
    } place: { temporary in
      guard rename(temporary.path, target.path) == 0 else { throw Self.error(errno, writing: target) }
      return true
    }
  }

  /// Puts a new file with `bytes` at `target`, where nothing is (Save Here Again, Save As): a new file
  /// beside it, flushed, then renamed into place, as `replace` does. The rename never replaces a file
  /// that appeared there meanwhile: then nothing is written, and the answer is false. The file gets
  /// `mode` — the mode a file gone from there had — less the umask and without setuid, setgid or sticky,
  /// as `open` gives it: never more open than a new file (0666 less the umask), which it gets when `mode`
  /// is nil. A remembered mode can be stale (review-saveux round 2): a 0666 file chmodded to 0600 must
  /// not come back world-writable, and a 0755 script still comes back runnable.
  func create(_ target: URL, with bytes: [UInt8], mode: mode_t? = nil) throws -> Bool {
    try writeBeside(target, bytes, mode: (mode ?? Self.newFileMode) & 0o777) { _ in
    } place: { temporary in
      try placeExclusively(temporary, at: target)
    }
  }

  /// Puts a new file with `bytes` in place of the link at `link`: the link itself, never the file it
  /// points to. The new file gets a new file's permissions.
  func replaceLink(_ link: URL, with bytes: [UInt8]) throws {
    _ = try writeBeside(link, bytes, mode: Self.newFileMode) { _ in
    } place: { temporary in
      guard rename(temporary.path, link.path) == 0 else { throw Self.error(errno, writing: link) }
      return true
    }
  }

  /// Renames `temporary` to `target` only where nothing is: false when something is. A volume that
  /// can't rename that way (exFAT answers `ENOTSUP`) gets the name claimed first, with a new empty file
  /// made only where nothing is (`O_EXCL`, which never follows a link), and `temporary` renamed over it.
  private func placeExclusively(_ temporary: URL, at target: URL) throws -> Bool {
    let code = renameExclusive(temporary.path, target.path)
    switch code {
    case 0: return true
    case EEXIST: return false
    case ENOTSUP, EINVAL: break
    default: throw Self.error(code, writing: target)
    }
    let claim = open(target.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, S_IRUSR | S_IWUSR)
    guard claim >= 0 else {
      guard errno == EEXIST else { throw Self.error(errno, writing: target) }
      return false
    }
    var claimed = stat()
    let isKnown = fstat(claim, &claimed) == 0
    close(claim)
    let failure = renameOverClaim(temporary.path, target.path)
    guard failure == 0 else {
      // Only the empty file this made, still there as it was made.
      var now = stat()
      if isKnown, lstat(target.path, &now) == 0, now.st_dev == claimed.st_dev, now.st_ino == claimed.st_ino,
        now.st_size == 0
      {
        unlink(target.path)
      }
      throw Self.error(failure, writing: target)
    }
    return true
  }

  /// A new file's mode before the umask.
  private static let newFileMode = mode_t(0o666)

  /// Writes `bytes` to a new file beside `target`, created with `mode` (less the umask); lets `prepare`
  /// finish it while it is open; flushes and closes it; then hands it to `place`, which puts it in place
  /// (true) or leaves it (false). A new file not put in place, or one a step failed on, is removed.
  private func writeBeside(
    _ target: URL, _ bytes: [UInt8], mode: mode_t,
    prepare: (_ descriptor: Int32) throws -> Void, place: (_ temporary: URL) throws -> Bool
  ) throws -> Bool {
    let temporary = target.deletingLastPathComponent()
      .appendingPathComponent(".commandos-save-\(UUID().uuidString)")
    let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, mode)
    guard descriptor >= 0 else { throw Self.error(errno, writing: target) }
    var isInPlace = false
    defer {
      if !isInPlace {
        unlink(temporary.path)
      }
    }
    do {
      try Self.write(bytes, to: descriptor, for: target)
      try prepare(descriptor)
      let synced = sync(descriptor)
      guard synced == 0 else { throw Self.error(synced, writing: target) }
    } catch {
      close(descriptor)
      throw error
    }
    guard close(descriptor) == 0 else { throw Self.error(errno, writing: target) }
    isInPlace = try place(temporary)
    return isInPlace
  }

  private static func write(_ bytes: [UInt8], to descriptor: Int32, for target: URL) throws {
    try bytes.withUnsafeBytes { buffer in
      var offset = 0
      while offset < buffer.count {
        let written = Darwin.write(descriptor, buffer.baseAddress! + offset, buffer.count - offset)
        if written < 0 {
          guard errno == EINTR else { throw error(errno, writing: target) }
          continue
        }
        offset += written
      }
    }
  }

  /// Copies each extended attribute of `source` to the new file. One that cannot be read or kept is
  /// reported (`dropped`) and skipped.
  private func copyAttributes(of source: URL, to descriptor: Int32) {
    let names: [[UInt8]]
    switch Self.attributeNames(of: source.path) {
    case .success(let found):
      names = found
    case .failure(let failure):
      dropped("(all: they could not be listed)", source, failure.code)
      return
    }
    for raw in names {
      let name = String(decoding: raw, as: UTF8.self)
      guard Array(name.utf8) == raw else {
        dropped(name, source, EILSEQ)
        continue
      }
      switch Self.readSized({ getxattr(source.path, name, $0, $1, 0, 0) }) {
      case .success(let value):
        let code = setAttribute(descriptor, name, value)
        if code != 0 {
          dropped(name, source, code)
        }
      case .failure(let failure):
        dropped(name, source, failure.code)
      }
    }
  }

  /// The names `listxattr` gives for `path`, as bytes.
  private static func attributeNames(of path: String) -> Result<[[UInt8]], AttributeFailure> {
    readSized { listxattr(path, $0?.assumingMemoryBound(to: CChar.self), $1, 0) }.map { list in
      list.split(separator: 0).map(Array.init)
    }
  }

  /// A value that `call` reads, asked for its size first. The size can change between the two calls
  /// (`ERANGE`), so it asks again, a few times at most.
  private static func readSized(
    _ call: (UnsafeMutableRawPointer?, Int) -> Int
  ) -> Result<[UInt8], AttributeFailure> {
    for _ in 0..<3 {
      let size = call(nil, 0)
      guard size >= 0 else { return .failure(AttributeFailure(code: errno)) }
      var bytes = [UInt8](repeating: 0, count: size)
      let read = bytes.withUnsafeMutableBytes { call($0.baseAddress, size) }
      if read >= 0 {
        return .success(Array(bytes.prefix(read)))
      }
      guard errno == ERANGE else { return .failure(AttributeFailure(code: errno)) }
    }
    return .failure(AttributeFailure(code: ERANGE))
  }

  /// The error a Foundation write would throw for `code`, naming `target`.
  private static func error(_ code: Int32, writing target: URL) -> CocoaError {
    let kind: CocoaError.Code =
      switch code {
      case EACCES, EPERM: .fileWriteNoPermission
      case ENOSPC, EDQUOT: .fileWriteOutOfSpace
      case EROFS: .fileWriteVolumeReadOnly
      case ENOENT: .fileNoSuchFile
      default: .fileWriteUnknown
      }
    return CocoaError(
      kind,
      userInfo: [
        NSFilePathErrorKey: target.path,
        NSUnderlyingErrorKey: POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO),
      ])
  }
}

private struct AttributeFailure: Error {
  let code: Int32
}
