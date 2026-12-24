#if DEBUG
import Foundation

/// Debug builds only (CX0 reviews): a check that runs right before every child process Corc starts, on the thread that
/// starts it. A Debug run with a Codex test home installs one that re-checks that home's device and inode
/// (`CodexTestHomeFlag.recheck`, a change stops the run) and refuses a Codex child whose project walk reaches a real
/// Codex home (`CodexTestHomeFlag.launchRefusal`). The spawn points that call it: the bounded runner (`SpawnedChild`), a
/// pane's launch (`SessionLauncher.makeConfiguration`, whose error the launch views show) and the `--help` probe
/// (`CodexCLIProbe`). None is installed in any other run. A Release build has none of this, and
/// `check-debug-hooks.sh` refuses one that names it.
public enum ChildStartCheck {
  /// Why one child must not start, in words for the owner.
  public struct Refusal: LocalizedError, Sendable {
    public let message: String

    public init(_ message: String) {
      self.message = message
    }

    public var errorDescription: String? { message }
  }

  /// `executable`: a path, or the command name a pane searches for. `workingFolder`: where the child would run.
  public typealias Check = @Sendable (_ executable: String, _ workingFolder: String) throws -> Void

  private static let lock = NSLock()
  nonisolated(unsafe) private static var check: Check?

  /// Installs the check; a later install replaces it (tests only: the App installs one at launch).
  public static func install(_ newCheck: Check?) {
    lock.withLock { check = newCheck }
  }

  /// Runs the check, if one is installed. Throws `Refusal`: the caller does not start this child.
  public static func run(executable: String, workingFolder: String) throws {
    try lock.withLock { check }?(executable, workingFolder)
  }
}
#endif
