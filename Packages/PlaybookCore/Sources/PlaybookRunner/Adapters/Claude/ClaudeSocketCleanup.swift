import CommandOSShell
import Darwin
import Foundation

/// Every `claude -p` run binds a messaging socket at `/tmp/cc-socks/<pid>.sock`, and a run that is
/// SIGKILLed leaves it behind; the next Claude start does not remove it (PB0 V7). This removes the
/// socket of one dead audit child — never another process's: only while that child is a zombie
/// (exited, not yet reaped, so its pid cannot belong to anyone else), only when the pid and start
/// time are the child's, and only a socket file (not a link) owned by this user.
/// `~/.claude/sessions` is left alone: the next Claude start cleans its own stale entries.
public struct ClaudeSocketCleanup: Sendable {
  public static let socketDirectory = "/tmp/cc-socks"

  public let directory: String

  public init(directory: String = ClaudeSocketCleanup.socketDirectory) {
    self.directory = directory
  }

  /// Returns whether a socket was removed.
  @discardableResult
  public func removeSocket(of child: ProcessStartIdentity) -> Bool {
    guard let present = ProcessStartIdentity.read(pid: child.pid), present.isSameProcess(as: child),
      Self.isZombie(child.pid)
    else { return false }
    let path = "\(directory)/\(child.pid).sock"
    var status = stat()
    guard lstat(path, &status) == 0, status.st_mode & S_IFMT == S_IFSOCK, status.st_uid == getuid() else {
      return false
    }
    return unlink(path) == 0
  }

  private static func isZombie(_ pid: Int32) -> Bool {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    // Third argument nonzero: the kernel returns a zombie's info only then.
    return proc_pidinfo(pid, PROC_PIDTBSDINFO, 1, &info, size) == size && info.pbi_status == UInt32(SZOMB)
  }
}
