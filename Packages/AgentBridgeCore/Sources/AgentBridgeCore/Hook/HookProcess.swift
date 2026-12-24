import Darwin
import Foundation

/// The process rules of `commandos-agent hook` (A4 addendum, I24). Our hook sits in the path of every
/// permission prompt, and Claude reads a hook's stdout as a decision (a JSON `allow` could approve a
/// tool) and its exit code 2 as a block. So on every path, errors and crashes included:
///
/// - stdout (and stderr) point at /dev/null — or are closed — before anything else runs;
/// - the work runs on its own 16 MB thread, and the process ends with `_exit(0)` when it is done or
///   when `deadline` passes — a stalled stdin, open or append is dropped, never waited for;
/// - a crash signal — a Swift trap or a stack overflow too — ends the process with status 0; the
///   handler runs on an alternate signal stack.
public enum HookProcess {
  /// The hard internal deadline, from the start of `run` (I24: at most 200 ms).
  public static let deadline: TimeInterval = 0.2

  /// Runs the hook and ends the process with status 0. Call it first in `main`.
  public static func run(arguments: [String], projector: SpoolLineProjector) -> Never {
    quiet(STDOUT_FILENO)
    quiet(STDERR_FILENO)
    CrashSignals.handle { _ in _exit(0) }
    Worker.installSignalStack()
    signal(SIGPIPE, SIG_IGN)
    let finished = DispatchSemaphore(value: 0)
    Worker.start {
      _ = HookRun.perform(arguments: arguments, stdin: STDIN_FILENO, projector: projector)
      finished.signal()
    }
    _ = finished.wait(timeout: .now() + deadline)
    _exit(0)
  }

  /// Points `descriptor` at /dev/null, or closes it when that fails: never a path to Claude.
  private static func quiet(_ descriptor: Int32) {
    if !DescriptorIO.silence(descriptor) { close(descriptor) }
  }
}
