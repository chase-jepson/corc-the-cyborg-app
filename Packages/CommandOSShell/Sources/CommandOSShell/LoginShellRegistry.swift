import Darwin
import Foundation

/// The login shells this process started and has not reaped yet (`LoginShellRun`). Quitting ends the
/// ones still running (`endRunning`): a shell stuck in its rc, or in an EXIT trap after it answered,
/// would otherwise outlive Corc with its whole process group (review N2).
final class LoginShellRegistry: @unchecked Sendable {
  static let shared = LoginShellRegistry()

  private let lock = NSLock()
  private var shells: Set<pid_t> = []
  private var isEnding = false

  /// A shell right after its spawn. Once quitting has begun, its group is killed at once instead: the
  /// run then ends without an environment.
  func add(_ pid: pid_t) {
    lock.withLock {
      guard !isEnding else { return Self.killGroup(pid) }
      shells.insert(pid)
    }
  }

  /// Right before the shell is reaped: after that, its pid and group id may be someone else's.
  func remove(_ pid: pid_t) {
    lock.withLock { _ = shells.remove(pid) }
  }

  /// Kills the group of every shell still running, as its deadline would: the shell, what its rc or
  /// EXIT trap runs, its background jobs. A shell that already exited is left alone, and so are its
  /// jobs. Each shell's run still reaps it.
  func endRunning() {
    lock.withLock {
      isEnding = true
      for pid in shells where !SpawnedChild.hasExited(pid) { Self.killGroup(pid) }
    }
  }

  /// The shell leads its own session, so its pid is its group's id. Only called while it is unreaped.
  private static func killGroup(_ pid: pid_t) {
    kill(-pid, SIGKILL)
    kill(pid, SIGKILL)
  }
}
