import CryptoKit
import Darwin
import Foundation

/// Where the bridge socket lives (§3.7, A14). `sun_path` holds 104 bytes with its closing NUL, so a
/// longer path can't be bound: such a data folder gets a short folder in `/private/tmp` instead, named
/// with the user id and a hash of the data folder, so the installed app and a Debug build with its own
/// data folder never share one.
public enum BridgeSocketPath: Sendable, Equatable {
  case inDataFolder(String)
  case fallback(folder: String, path: String)

  /// The longest socket path `bind` takes.
  public static let maximumBytes = 103

  public var path: String {
    switch self {
    case .inDataFolder(let path): path
    case .fallback(_, let path): path
    }
  }
}

extension AgentDataLayout {
  public static let socketFallbackParent = "/private/tmp"
  static let socketFallbackHashCharacters = 12

  /// `run/agent.sock`, or `/private/tmp/commandos-<uid>-<hash of the data folder>/agent.sock` when that
  /// is longer than 103 bytes. The server and every helper compute it from the same data folder path.
  public func bridgeSocketPath(userID: uid_t = getuid()) -> BridgeSocketPath {
    let preferred = runFolder.appendingPathComponent(Self.socketFileName, isDirectory: false).path
    if preferred.utf8.count <= BridgeSocketPath.maximumBytes { return .inDataFolder(preferred) }
    let digest = SHA256.hash(data: Data(dataFolder.path.utf8)).map { String(format: "%02x", $0) }.joined()
    let folder = Self.socketFallbackParent + "/commandos-\(userID)-" + digest.prefix(Self.socketFallbackHashCharacters)
    return .fallback(folder: folder, path: folder + "/" + Self.socketFileName)
  }

  /// This process's right to serve the bridge (A14): `run/agent.lock`, taken without waiting. nil when
  /// another Corc holds it — that process serves the socket, and this one runs with no bridge and
  /// never touches the socket. A fallback folder is made 0700 here and must be this user's alone.
  public func claimBridgeSocket(userID: uid_t = getuid()) throws -> BridgeSocketClaim? {
    try makeRunFolder()
    guard let lock = try WriterLock.tryAcquire(bridgeLockFile) else { return nil }
    let socketPath = bridgeSocketPath(userID: userID)
    if case .fallback(let folder, _) = socketPath {
      do {
        try Self.prepareFallbackFolder(folder, userID: userID)
      } catch {
        lock.release()
        throw error
      }
    }
    return BridgeSocketClaim(socketPath: socketPath, lock: lock)
  }

  /// The `/private/tmp` folder is shared with every user, so one already there must be a real folder
  /// (not a link) owned by `userID`; it is set to 0700.
  static func prepareFallbackFolder(_ path: String, userID: uid_t) throws {
    if mkdir(path, PrivateFiles.folderMode) != 0, errno != EEXIST {
      throw AgentDataError.writeFailed(path, errno)
    }
    var info = stat()
    guard lstat(path, &info) == 0 else { throw AgentDataError.writeFailed(path, errno) }
    guard info.st_mode & S_IFMT == S_IFDIR else {
      throw AgentDataError.notPrivate(path: path, reason: "it is not a folder")
    }
    guard info.st_uid == userID else { throw AgentDataError.notPrivate(path: path, reason: "another user owns it") }
    if info.st_mode & 0o777 != PrivateFiles.folderMode, chmod(path, PrivateFiles.folderMode) != 0 {
      throw AgentDataError.writeFailed(path, errno)
    }
  }
}

/// Held by the one process that serves the bridge socket (A14). Only the holder binds the socket, and
/// only the holder removes a leftover one — never a socket another live process serves, and never
/// anything that is not a socket.
public final class BridgeSocketClaim: @unchecked Sendable {
  public let socketPath: BridgeSocketPath
  private let lock: WriterLock

  init(socketPath: BridgeSocketPath, lock: WriterLock) {
    self.socketPath = socketPath
    self.lock = lock
  }

  /// Held, and `run/agent.lock` is still the file this claim locked: if something removed or replaced
  /// it, another Corc may claim the bridge, so this one no longer may touch the socket.
  public var isHeld: Bool { lock.isStillAtPath }

  /// Removes a socket file left at the path by a process that has ended, before a bind. Returns false
  /// when nothing is there. Throws `notASocket` for a file, folder or link, and `socketInUse` when a
  /// connect succeeds — someone still serves it.
  @discardableResult
  public func removeStaleSocket() throws -> Bool {
    guard lock.isStillAtPath else { throw AgentDataError.claimReleased }
    let path = socketPath.path
    var info = stat()
    guard lstat(path, &info) == 0 else {
      if errno == ENOENT { return false }
      throw AgentDataError.writeFailed(path, errno)
    }
    guard info.st_mode & S_IFMT == S_IFSOCK else { throw AgentDataError.notASocket(path) }
    guard !UnixSocket.isServed(path) else { throw AgentDataError.socketInUse(path) }
    guard unlink(path) == 0 else {
      // Gone between the look and the unlink: nothing was removed.
      if errno == ENOENT { return false }
      throw AgentDataError.writeFailed(path, errno)
    }
    return true
  }

  /// Gives the bridge up; another Corc may take it. Close the listener first: from here on a
  /// stale-socket check by the next holder can't tell a busy listener from a dead one.
  public func release() {
    lock.release()
  }
}

/// Unix-domain socket addresses.
enum UnixSocket {
  /// Runs `body` with `path` as a `sockaddr_un`; nil when the path is too long to bind.
  static func withAddress<T>(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T? {
    var address = sockaddr_un()
    let bytes = Array(path.utf8)
    guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
    address.sun_family = sa_family_t(AF_UNIX)
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    withUnsafeMutableBytes(of: &address.sun_path) { raw in
      raw.copyBytes(from: bytes)
      raw[bytes.count] = 0
    }
    return withUnsafePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
  }

  /// Something may accept connections on `path`. Only "refused" (nobody listens) and "no such file" read
  /// as not served; any other answer — or no way to ask — reads as served, so a socket that may be live
  /// is never removed. A listener with a full backlog also answers "refused": the bridge lock, not this
  /// check, keeps a live socket safe, so a server closes its listener before it releases its claim.
  static func isServed(_ path: String) -> Bool {
    let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
    guard descriptor >= 0 else { return true }
    defer { close(descriptor) }
    guard let result = withAddress(path, { connect(descriptor, $0, $1) }) else { return true }
    guard result != 0 else { return true }
    return errno != ECONNREFUSED && errno != ENOENT
  }
}
