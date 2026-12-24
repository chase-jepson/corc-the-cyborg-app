import AgentStateCore
import Darwin
import Foundation

/// `commandos-agent statusline` (plan §3.3 #2, A5 final form, S5 #7, PF5): Claude's status line in a
/// Corc pane. It reads the stdin Claude gives the status line, appends a small projection to the
/// agent's spool — the Claude context source — then hands the same bytes to the user's own status-line
/// command and becomes it with `execve(/bin/sh -c <command>)`, in the same cwd and env.
///
/// - No cap and no process group of its own: Claude aborts the in-flight status-line run every time it
///   starts a new one, and its own abort and timeout govern the user's command exactly as without
///   Corc (Final confirm #1).
/// - The helper never writes to stdout itself; the output and exit code are the user's command's own.
///   Its stderr points at /dev/null until the exec (so a crash report of its own never reaches his
///   stderr) and is handed back to his command unchanged.
/// - A spool failure — a stall past `spoolBudget`, or a crash, a stack overflow included — never
///   skips the exec: the exec is fully prepared before the spool starts, and the crash handler (on an
///   alternate signal stack) performs it.
/// - No command, or a command that is itself `commandos-agent statusline`: nothing is printed.
public enum StatusLineRelay {
  /// How long the spool append may take before the exec goes ahead without it.
  public static let spoolBudget: TimeInterval = 0.2
  /// Where the user's command runs, as Claude runs a status-line command.
  public static let shellPath = "/bin/sh"
  /// Fallback folder for a staged stdin when the data root can't take one.
  static let fallbackTemporaryFolder = "/private/tmp"

  /// Never returns: it becomes the user's command, or exits 0 with nothing printed.
  public static func run(
    arguments: [String], projector: SpoolLineProjector, ownExecutablePath: String?,
    now: @escaping @Sendable () -> Date = Date.init
  ) -> Never {
    let invocation = try? HelperInvocation.parse(arguments)
    let command = (try? HelperInvocation.statusLineCommand(in: arguments)) ?? nil
    let input = DescriptorIO.readToEnd(STDIN_FILENO).data
    ShellHandoff.setStderrAside()
    Worker.installSignalStack()
    guard let command, !command.isEmpty, !StatusLineSelfChain.isHelperStatusLine(command, ownExecutablePath: ownExecutablePath)
    else {
      CrashSignals.handle { _ in _exit(0) }
      if let invocation { spool(input, invocation: invocation, projector: projector, now: now) }
      _exit(0)
    }
    let folders = (invocation.map { [$0.dataRoot] } ?? []) + [fallbackTemporaryFolder]
    ShellHandoff.prepare(stdin: StdinStaging.stage(input, temporaryFolders: folders), command: command)
    let replaced = CrashSignals.handle { _ in ShellHandoff.become() }
    if let invocation { spool(input, invocation: invocation, projector: projector, now: now) }
    CrashSignals.restore(replaced)
    ShellHandoff.become()
  }

  /// Appends the projection on a 16 MB thread and waits at most `spoolBudget`; whatever happens there
  /// stays there. Input nested too deeply to decode safely is spooled as unreadable.
  static func spool(
    _ input: Data, invocation: HelperInvocation, projector: SpoolLineProjector, now: @escaping @Sendable () -> Date
  ) {
    guard let path = try? invocation.signalsFilePath() else { return }
    let readable = JSONDepth.exceeds(input) ? Data() : input
    let finished = DispatchSemaphore(value: 0)
    Worker.start {
      _ = SpoolAppender.append(projector.statusLine(readable, invocation.agent, now()), to: path)
      finished.signal()
    }
    _ = finished.wait(timeout: .now() + spoolBudget)
  }
}

/// Everything the exec needs, prepared up front so that `become()` only calls async-signal-safe
/// functions (`dup2`, `close`, `execv`, `_exit`) and can run from a crash handler.
enum ShellHandoff {
  nonisolated(unsafe) static var stdin: Int32 = -1
  /// The inherited stderr, kept aside (close-on-exec) while fd 2 points at /dev/null.
  nonisolated(unsafe) static var stderr: Int32 = -1
  /// The signal mask the helper was started with. A crash handler runs with its signal blocked and
  /// `execve` keeps the mask, so `become()` puts this one back first.
  nonisolated(unsafe) static var mask = sigset_t()
  nonisolated(unsafe) static var path: UnsafeMutablePointer<CChar>?
  nonisolated(unsafe) static var argv: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?

  /// Keeps the inherited stderr aside and points fd 2 at /dev/null.
  static func setStderrAside() {
    stderr = fcntl(STDERR_FILENO, F_DUPFD_CLOEXEC, 3)
    if stderr >= 0 { DescriptorIO.silence(STDERR_FILENO) }
  }

  /// `stdin`: the staged descriptor, or nil for /dev/null.
  static func prepare(stdin staged: Int32?, command: String) {
    pthread_sigmask(SIG_SETMASK, nil, &mask)
    stdin = staged ?? open("/dev/null", O_RDONLY | O_CLOEXEC)
    path = strdup(StatusLineRelay.shellPath)
    let words = UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>.allocate(capacity: 4)
    words[0] = strdup(StatusLineRelay.shellPath)
    words[1] = strdup("-c")
    words[2] = strdup(command)
    words[3] = nil
    argv = words
  }

  /// `execv(/bin/sh, [/bin/sh, -c, command])` with the staged stdin, the inherited environment and
  /// the inherited signal mask; 127 if it fails.
  static func become() -> Never {
    sigprocmask(SIG_SETMASK, &mask, nil)
    let staged = stdin
    if staged >= 0, staged != STDIN_FILENO {
      dup2(staged, STDIN_FILENO)
      close(staged)
    }
    let aside = stderr
    if aside >= 0 { dup2(aside, STDERR_FILENO) }
    if let path, let argv { execv(path, argv) }
    _exit(127)
  }
}
